import json

import boto3
import pytest
from moto import mock_aws

from worker import poll_once


@pytest.fixture
def aws():
    # moto fakes AWS inside your computer: nothing real is created or billed
    with mock_aws():
        region = "ap-southeast-2"
        sqs = boto3.client("sqs", region_name=region)
        ddb = boto3.resource("dynamodb", region_name=region)
        table = ddb.create_table(
            TableName="orders",
            KeySchema=[{"AttributeName": "orderId", "KeyType": "HASH"}],
            AttributeDefinitions=[{"AttributeName": "orderId", "AttributeType": "S"}],
            BillingMode="PAY_PER_REQUEST",
        )
        queue_url = sqs.create_queue(QueueName="orders")["QueueUrl"]
        yield sqs, queue_url, table


def send(sqs, queue_url, body):
    sqs.send_message(QueueUrl=queue_url, MessageBody=body)


def test_order_is_saved(aws):
    sqs, queue_url, table = aws
    send(sqs, queue_url, json.dumps({"orderId": "1", "item": "book"}))
    poll_once(sqs, queue_url, table)
    assert table.get_item(Key={"orderId": "1"})["Item"]["item"] == "book"


def test_duplicate_order_is_saved_only_once(aws):
    sqs, queue_url, table = aws
    send(sqs, queue_url, json.dumps({"orderId": "1", "item": "book"}))
    send(sqs, queue_url, json.dumps({"orderId": "1", "item": "book"}))
    poll_once(sqs, queue_url, table)
    assert table.scan()["Count"] == 1


def test_bad_message_is_not_deleted(aws):
    sqs, queue_url, table = aws
    send(sqs, queue_url, "this is not json")
    poll_once(sqs, queue_url, table)
    assert table.scan()["Count"] == 0
    attrs = sqs.get_queue_attributes(
        QueueUrl=queue_url,
        AttributeNames=["ApproximateNumberOfMessagesNotVisible", "ApproximateNumberOfMessages"],
    )["Attributes"]
    # still in the queue (hidden until retry), so SQS can retry it or send it to the DLQ
    assert int(attrs["ApproximateNumberOfMessagesNotVisible"]) + int(attrs["ApproximateNumberOfMessages"]) == 1
