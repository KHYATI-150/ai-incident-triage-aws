import json
import logging
import os
import uuid

import boto3
from flask import Flask, jsonify, request

app = Flask(__name__)
logging.basicConfig(level=logging.INFO, format="%(message)s")
log = logging.getLogger("orders-api")

# If QUEUE_URL is set, orders go to SQS. If not, we just log them (local testing).
QUEUE_URL = os.environ.get("QUEUE_URL")
sqs = boto3.client("sqs") if QUEUE_URL else None


@app.get("/health")
def health():
    # The load balancer will call this later to check the service is alive
    return jsonify(status="ok")


@app.post("/orders")
def create_order():
    order = request.get_json(silent=True) or {}

    if not order.get("items"):
        return jsonify(error="'items' is required"), 400

    # Use the client's orderId if given (helps avoid duplicates), else make one
    order["orderId"] = order.get("orderId") or str(uuid.uuid4())

    if sqs:
        sqs.send_message(QueueUrl=QUEUE_URL, MessageBody=json.dumps(order))

    # Structured log line: easy for CloudWatch and the AI triage to read later
    log.info(json.dumps({"event": "order_accepted", "orderId": order["orderId"]}))
    return jsonify(orderId=order["orderId"], status="queued"), 202


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8081)
