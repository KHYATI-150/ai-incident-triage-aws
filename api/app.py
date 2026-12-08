import json
import logging
import os
import time
import uuid
from datetime import datetime, timezone

import boto3
from flask import Flask, g, jsonify, request

app = Flask(__name__)
logging.basicConfig(level=logging.INFO, format="%(message)s")
log = logging.getLogger("orders-api")

# If QUEUE_URL is set, orders go to SQS. If not, we just log them (local testing).
QUEUE_URL = os.environ.get("QUEUE_URL")
sqs = boto3.client("sqs") if QUEUE_URL else None


def log_event(event, **fields):
    # One JSON object per line, always with a timestamp and the service name.
    # CloudWatch metric filters and the AI triage both read these lines.
    record = {
        "ts": datetime.now(timezone.utc).isoformat(),
        "service": "orders-api",
        "event": event,
        **fields,
    }
    log.info(json.dumps(record))


@app.before_request
def start_timer():
    g.start = time.time()


@app.after_request
def log_request(response):
    if request.path != "/health":  # the load balancer calls this every few seconds
        log_event(
            "request",
            method=request.method,
            path=request.path,
            status=response.status_code,
            latency_ms=round((time.time() - g.start) * 1000),
        )
    return response


@app.get("/health")
def health():
    return jsonify(status="ok")


@app.post("/orders")
def create_order():
    order = request.get_json(silent=True) or {}

    if not order.get("items"):
        return jsonify(error="'items' is required"), 400

    # Use the client's orderId if given (helps avoid duplicates), else make one
    order["orderId"] = order.get("orderId") or str(uuid.uuid4())

    if sqs:
        try:
            sqs.send_message(QueueUrl=QUEUE_URL, MessageBody=json.dumps(order))
        except Exception as err:
            log_event("enqueue_failed", orderId=order["orderId"], error=str(err))
            return jsonify(error="could not queue order"), 503

    log_event("order_accepted", orderId=order["orderId"])
    return jsonify(orderId=order["orderId"], status="queued"), 202


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("PORT", 8081)))
