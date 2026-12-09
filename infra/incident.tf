# Day 14: when an orders-* alarm fires, EventBridge runs a Lambda that
# gathers the evidence (queues, metrics, ECS state, error logs) into one report.
# Sits in the infra folder next to main.tf, ecs.tf, worker.tf and observability.tf.

data "archive_file" "collector" {
  type        = "zip"
  source_file = "${path.module}/../incident-collector/collector.py"
  output_path = "${path.module}/.build/collector.zip"
}

resource "aws_cloudwatch_log_group" "collector" {
  name              = "/aws/lambda/orders-incident-collector"
  retention_in_days = 1
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "collector" {
  name               = "orders-incident-collector"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

# Read-only access to exactly the evidence it needs, nothing else
resource "aws_iam_role_policy" "collector" {
  name = "read-incident-evidence"
  role = aws_iam_role.collector.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "WriteOwnLogs"
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.collector.arn}:*"
      },
      {
        Sid    = "ReadServiceLogs"
        Effect = "Allow"
        Action = ["logs:FilterLogEvents"]
        Resource = [
          "${aws_cloudwatch_log_group.api.arn}:*",
          "${aws_cloudwatch_log_group.worker.arn}:*"
        ]
      },
      {
        Sid      = "ReadMetrics"
        Effect   = "Allow"
        Action   = ["cloudwatch:GetMetricData"]
        Resource = "*" # this action does not support resource-level limits
      },
      {
        Sid      = "ReadQueueDepth"
        Effect   = "Allow"
        Action   = ["sqs:GetQueueAttributes"]
        Resource = [aws_sqs_queue.orders.arn, aws_sqs_queue.orders_dlq.arn]
      },
      {
        Sid      = "ReadServiceState"
        Effect   = "Allow"
        Action   = ["ecs:DescribeServices"]
        Resource = [aws_ecs_service.api.id, aws_ecs_service.worker.id]
      }
    ]
  })
}

resource "aws_lambda_function" "collector" {
  function_name    = "orders-incident-collector"
  role             = aws_iam_role.collector.arn
  runtime          = "python3.12"
  handler          = "collector.handler"
  filename         = data.archive_file.collector.output_path
  source_code_hash = data.archive_file.collector.output_base64sha256
  timeout          = 60
  memory_size      = 256

  environment {
    variables = {
      API_LOG_GROUP    = aws_cloudwatch_log_group.api.name
      WORKER_LOG_GROUP = aws_cloudwatch_log_group.worker.name
      CLUSTER          = aws_ecs_cluster.main.name
      SERVICES         = "${aws_ecs_service.api.name},${aws_ecs_service.worker.name}"
      ORDERS_QUEUE_URL = aws_sqs_queue.orders.id
      DLQ_URL          = aws_sqs_queue.orders_dlq.id
      QUEUE_NAME       = aws_sqs_queue.orders.name
      DLQ_NAME         = aws_sqs_queue.orders_dlq.name
      LB_DIMENSION     = aws_lb.api.arn_suffix
    }
  }

  depends_on = [aws_cloudwatch_log_group.collector]
}

# ---------- Trigger: any orders-* alarm entering ALARM ----------
resource "aws_cloudwatch_event_rule" "alarm_fired" {
  name        = "orders-alarm-to-collector"
  description = "Run the incident collector when an orders alarm fires"
  event_pattern = jsonencode({
    source        = ["aws.cloudwatch"]
    "detail-type" = ["CloudWatch Alarm State Change"]
    detail = {
      alarmName = [{ prefix = "orders-" }]
      state     = { value = ["ALARM"] }
    }
  })
}

resource "aws_cloudwatch_event_target" "collector" {
  rule = aws_cloudwatch_event_rule.alarm_fired.name
  arn  = aws_lambda_function.collector.arn
}

resource "aws_lambda_permission" "events" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.collector.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.alarm_fired.arn
}
