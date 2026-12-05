terraform {
  required_version = ">= 1.5"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }
}

provider "aws" {
  region = "ap-southeast-2" # Ireland
}

# Queue for failed orders (the dead-letter queue)
resource "aws_sqs_queue" "orders_dlq" {
  name = "orders-dlq"
}

# Main orders queue. After 3 failed attempts a message moves to the DLQ.
resource "aws_sqs_queue" "orders" {
  name                       = "orders"
  visibility_timeout_seconds = 60

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.orders_dlq.arn
    maxReceiveCount    = 3
  })
}

# Orders table. Provisioned 5/5 stays inside the always-free allowance.
resource "aws_dynamodb_table" "orders" {
  name           = "orders"
  billing_mode   = "PROVISIONED"
  read_capacity  = 5
  write_capacity = 5
  hash_key       = "orderId"

  attribute {
    name = "orderId"
    type = "S"
  }
}

output "orders_queue_url" {
  value = aws_sqs_queue.orders.id
}
