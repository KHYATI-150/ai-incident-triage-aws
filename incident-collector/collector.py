import json
import os
import time
from datetime import datetime, timedelta, timezone

import boto3

REGION = os.environ.get("AWS_REGION", "ap-southeast-2")
LOOKBACK_MIN = 15

logs = boto3.client("logs", region_name=REGION)
cw = boto3.client("cloudwatch", region_name=REGION)
ecs = boto3.client("ecs", region_name=REGION)
sqs = boto3.client("sqs", region_name=REGION)

API_LOG_GROUP = os.environ.get("API_LOG_GROUP", "")
WORKER_LOG_GROUP = os.environ.get("WORKER_LOG_GROUP", "")
CLUSTER = os.environ.get("CLUSTER", "")
SERVICES = [s for s in os.environ.get("SERVICES", "").split(",") if s]
QUEUE_URLS = {
    "orders": os.environ.get("ORDERS_QUEUE_URL", ""),
    "orders-dlq": os.environ.get("DLQ_URL", ""),
}
QUEUE_NAME = os.environ.get("QUEUE_NAME", "orders")
DLQ_NAME = os.environ.get("DLQ_NAME", "orders-dlq")
LB_DIMENSION = os.environ.get("LB_DIMENSION", "")


def safe(fn):
    """Run one evidence step. A failure in one step must not stop the report."""
    try:
        return fn()
    except Exception as err:  # noqa: BLE001
        return {"error": f"{type(err).__name__}: {err}"}


def queue_snapshot():
    out = {}
    for name, url in QUEUE_URLS.items():
        if not url:
            continue
        attrs = sqs.get_queue_attributes(
            QueueUrl=url,
            AttributeNames=["ApproximateNumberOfMessages", "ApproximateNumberOfMessagesNotVisible"],
        )["Attributes"]
        out[name] = {
            "waiting": int(attrs["ApproximateNumberOfMessages"]),
            "in_flight": int(attrs["ApproximateNumberOfMessagesNotVisible"]),
        }
    return out


def metric_query(qid, namespace, metric, dims, stat):
    return {
        "Id": qid,
        "MetricStat": {
            "Metric": {
                "Namespace": namespace,
                "MetricName": metric,
                "Dimensions": [{"Name": k, "Value": v} for k, v in dims.items()],
            },
            "Period": 60,
            "Stat": stat,
        },
        "ReturnData": True,
    }


def metrics_summary(end):
    start = end - timedelta(minutes=LOOKBACK_MIN)
    queries = [
        metric_query("queue_waiting", "AWS/SQS", "ApproximateNumberOfMessagesVisible", {"QueueName": QUEUE_NAME}, "Maximum"),
        metric_query("oldest_order_age_s", "AWS/SQS", "ApproximateAgeOfOldestMessage", {"QueueName": QUEUE_NAME}, "Maximum"),
        metric_query("dlq_waiting", "AWS/SQS", "ApproximateNumberOfMessagesVisible", {"QueueName": DLQ_NAME}, "Maximum"),
        metric_query("orders_accepted", "OrdersPlatform", "OrdersAccepted", {}, "Sum"),
        metric_query("orders_saved", "OrdersPlatform", "OrdersSaved", {}, "Sum"),
        metric_query("orders_failed", "OrdersPlatform", "OrdersFailed", {}, "Sum"),
    ]
    if LB_DIMENSION:
        lb = {"LoadBalancer": LB_DIMENSION}
        queries += [
            metric_query("api_requests", "AWS/ApplicationELB", "RequestCount", lb, "Sum"),
            metric_query("api_5xx", "AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", lb, "Sum"),
        ]
    resp = cw.get_metric_data(MetricDataQueries=queries, StartTime=start, EndTime=end)
    out = {}
    for r in resp["MetricDataResults"]:
        # newest first from the API; put oldest first so it reads like a timeline
        values = [round(v, 2) for v in reversed(r.get("Values", []))]
        out[r["Id"]] = {
            "last": values[-1] if values else None,
            "max": max(values) if values else None,
            "minutes_with_data": len(values),
            "values_oldest_to_newest": values[-LOOKBACK_MIN:],
        }
    return out


def log_evidence(group, pattern, end):
    if not group:
        return {"error": "log group not configured"}
    start_ms = int((end - timedelta(minutes=LOOKBACK_MIN)).timestamp() * 1000)
    resp = logs.filter_log_events(
        logGroupName=group,
        startTime=start_ms,
        filterPattern=pattern,
        limit=50,
    )
    events = resp.get("events", [])
    samples = [e["message"].strip()[:300] for e in events[-5:]]
    return {"matching_lines": len(events), "latest_samples": samples}


def ecs_status():
    if not CLUSTER or not SERVICES:
        return {"error": "cluster/services not configured"}
    resp = ecs.describe_services(cluster=CLUSTER, services=SERVICES)
    out = {}
    for s in resp.get("services", []):
        out[s["serviceName"]] = {
            "running": s["runningCount"],
            "desired": s["desiredCount"],
            "pending": s["pendingCount"],
            "recent_events": [e["message"][:200] for e in s.get("events", [])[:3]],
        }
    if resp.get("failures"):
        out["failures"] = [f.get("reason", "unknown") for f in resp["failures"]]
    return out


def handler(event, context):
    detail = event.get("detail", {})
    state = detail.get("state", {})
    end = datetime.now(timezone.utc)

    report = {
        "service": "incident-collector",
        "event": "incident_report",
        "generated_at": end.isoformat(),
        "alarm": {
            "name": detail.get("alarmName"),
            "state": state.get("value"),
            "reason": state.get("reason"),
            "since": state.get("timestamp"),
            "description": detail.get("configuration", {}).get("description"),
        },
        "queues_now": safe(queue_snapshot),
        "metrics_last_15_min": safe(lambda: metrics_summary(end)),
        "ecs_services": safe(ecs_status),
        "worker_failures_in_logs": safe(
            lambda: log_evidence(WORKER_LOG_GROUP, '{ $.event = "order_failed" }', end)
        ),
        "api_errors_in_logs": safe(
            lambda: log_evidence(API_LOG_GROUP, '{ ($.event = "enqueue_failed") || ($.status >= 500) }', end)
        ),
    }

    # One JSON line per incident: easy to search, and what the AI step will read next
    print(json.dumps(report, default=str))
    return {"ok": True, "alarm": report["alarm"]["name"]}
