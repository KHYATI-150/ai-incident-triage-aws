import json
import logging
import os
from datetime import datetime, timezone

import boto3
from botocore.exceptions import ClientError

logging.basicConfig(level=logging.INFO, format="%(message)s")
log = logging.getLogger("orders-worker")


def log_event(event, **fields):
    # One JSON object per line, always with a timestamp and the service name
    record = {
        "ts": datetime.now(timezone.utc).isoformat(),
        "service": "orders-worker",
        "event": event,
        **fields,
    }
    log.info(json.dumps(record))


def process_message(body, table):
    """Save one order. Returns ('saved' or 'duplicate', orderId). Raises on bad data."""
    order = json.loads(body)  # bad JSON raises an error on purpose
    if "orderId" not in order:
        raise ValueError("order has no orderId")

    try:
        # Only write if this orderId does not exist yet (this prevents duplicates)
        table.put_item(
            Item=order,
            ConditionExpression="attribute_not_exists(orderId)",
        )
        return "saved", order["orderId"]
    except ClientError as err:
        if err.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return "duplicate", order["orderId"]
        raise


def poll_once(sqs, queue_url, table):
    """Read up to 10 messages and process them."""
    resp = sqs.receive_message(
        QueueUrl=queue_url,
        MaxNumberOfMessages=10,
        WaitTimeSeconds=5,  # long polling: fewer empty requests
        AttributeNames=["ApproximateReceiveCount"],
    )
    for msg in resp.get("Messages", []):
        attempt = int(msg.get("Attributes", {}).get("ApproximateReceiveCount", 1))
        try:
            result, order_id = process_message(msg["Body"], table)
        except Exception as err:
            # Do NOT delete: SQS retries it, and after 3 tries it goes to the DLQ
            log_event(
                "order_failed",
                messageId=msg["MessageId"],
                attempt=attempt,
                errorType=type(err).__name__,
                error=str(err),
            )
            continue

        sqs.delete_message(QueueUrl=queue_url, ReceiptHandle=msg["ReceiptHandle"])
        log_event("order_" + result, messageId=msg["MessageId"], orderId=order_id)


def main():
    queue_url = os.environ["QUEUE_URL"]
    table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
    sqs = boto3.client("sqs")
    log_event("worker_started", queue=queue_url)
    while True:
        poll_once(sqs, queue_url, table)


if __name__ == "__main__":
    main()
