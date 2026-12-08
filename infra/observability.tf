# Day 12: metrics from the logs, alarms, and a dashboard.
# Sits in the infra folder next to main.tf, ecs.tf and worker.tf.

locals {
  region = "ap-southeast-2"
}

# ---------- Turn log lines into numbers (custom metrics) ----------
resource "aws_cloudwatch_log_metric_filter" "orders_accepted" {
  name           = "orders-accepted"
  log_group_name = aws_cloudwatch_log_group.api.name
  pattern        = "{ $.event = \"order_accepted\" }"

  metric_transformation {
    name      = "OrdersAccepted"
    namespace = "OrdersPlatform"
    value     = "1"
    unit      = "Count"
  }
}

resource "aws_cloudwatch_log_metric_filter" "orders_saved" {
  name           = "orders-saved"
  log_group_name = aws_cloudwatch_log_group.worker.name
  pattern        = "{ $.event = \"order_saved\" }"

  metric_transformation {
    name      = "OrdersSaved"
    namespace = "OrdersPlatform"
    value     = "1"
    unit      = "Count"
  }
}

resource "aws_cloudwatch_log_metric_filter" "orders_failed" {
  name           = "orders-failed"
  log_group_name = aws_cloudwatch_log_group.worker.name
  pattern        = "{ $.event = \"order_failed\" }"

  metric_transformation {
    name      = "OrdersFailed"
    namespace = "OrdersPlatform"
    value     = "1"
    unit      = "Count"
  }
}

# ---------- Alarms ----------
# Orders are piling up in the queue: the worker is slow or down
resource "aws_cloudwatch_metric_alarm" "queue_backlog" {
  alarm_name          = "orders-queue-backlog"
  alarm_description   = "More than 10 orders waiting in the queue for 2 minutes"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.orders.name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 10
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}

# The oldest waiting order is getting stale
resource "aws_cloudwatch_metric_alarm" "oldest_message_age" {
  alarm_name          = "orders-oldest-message-age"
  alarm_description   = "The oldest order in the queue has waited more than 2 minutes"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateAgeOfOldestMessage"
  dimensions          = { QueueName = aws_sqs_queue.orders.name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 120
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}

# Anything in the dead-letter queue means an order failed 3 times
resource "aws_cloudwatch_metric_alarm" "dlq_not_empty" {
  alarm_name          = "orders-dlq-not-empty"
  alarm_description   = "At least one order has landed in the dead-letter queue"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.orders_dlq.name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

# The worker logged a failed order
resource "aws_cloudwatch_metric_alarm" "orders_failed" {
  alarm_name          = "orders-worker-failures"
  alarm_description   = "The worker reported a failed order"
  namespace           = "OrdersPlatform"
  metric_name         = "OrdersFailed"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

# Customers are getting server errors from the API
resource "aws_cloudwatch_metric_alarm" "alb_5xx" {
  alarm_name          = "orders-api-5xx"
  alarm_description   = "The API returned a server error"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  dimensions          = { LoadBalancer = aws_lb.api.arn_suffix }
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

# A container failed its health check
resource "aws_cloudwatch_metric_alarm" "unhealthy_hosts" {
  alarm_name          = "orders-api-unhealthy-containers"
  alarm_description   = "At least one API container is failing health checks"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions = {
    LoadBalancer = aws_lb.api.arn_suffix
    TargetGroup  = aws_lb_target_group.api.arn_suffix
  }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}

# ---------- Dashboard ----------
resource "aws_cloudwatch_dashboard" "main" {
  dashboard_name = "orders-platform"

  dashboard_body = jsonencode({
    widgets = [
      {
        type = "alarm", x = 0, y = 0, width = 24, height = 3
        properties = {
          title = "Alarm status"
          alarms = [
            aws_cloudwatch_metric_alarm.queue_backlog.arn,
            aws_cloudwatch_metric_alarm.oldest_message_age.arn,
            aws_cloudwatch_metric_alarm.dlq_not_empty.arn,
            aws_cloudwatch_metric_alarm.orders_failed.arn,
            aws_cloudwatch_metric_alarm.alb_5xx.arn,
            aws_cloudwatch_metric_alarm.unhealthy_hosts.arn
          ]
        }
      },
      {
        type = "metric", x = 0, y = 3, width = 12, height = 6
        properties = {
          title  = "Orders: accepted, saved, failed (per minute)"
          region = local.region
          view   = "timeSeries"
          stat   = "Sum"
          period = 60
          metrics = [
            ["OrdersPlatform", "OrdersAccepted"],
            ["OrdersPlatform", "OrdersSaved"],
            ["OrdersPlatform", "OrdersFailed"]
          ]
        }
      },
      {
        type = "metric", x = 12, y = 3, width = 12, height = 6
        properties = {
          title  = "Queue depth: waiting orders and dead-letter queue"
          region = local.region
          view   = "timeSeries"
          stat   = "Maximum"
          period = 60
          metrics = [
            ["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", aws_sqs_queue.orders.name],
            ["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", aws_sqs_queue.orders_dlq.name]
          ]
        }
      },
      {
        type = "metric", x = 0, y = 9, width = 12, height = 6
        properties = {
          title  = "Age of the oldest waiting order (seconds)"
          region = local.region
          view   = "timeSeries"
          stat   = "Maximum"
          period = 60
          metrics = [
            ["AWS/SQS", "ApproximateAgeOfOldestMessage", "QueueName", aws_sqs_queue.orders.name]
          ]
        }
      },
      {
        type = "metric", x = 12, y = 9, width = 12, height = 6
        properties = {
          title  = "API traffic: requests and server errors"
          region = local.region
          view   = "timeSeries"
          stat   = "Sum"
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", aws_lb.api.arn_suffix],
            ["AWS/ApplicationELB", "HTTPCode_Target_5XX_Count", "LoadBalancer", aws_lb.api.arn_suffix]
          ]
        }
      },
      {
        type = "metric", x = 0, y = 15, width = 12, height = 6
        properties = {
          title  = "API response time (seconds)"
          region = local.region
          view   = "timeSeries"
          stat   = "Average"
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", aws_lb.api.arn_suffix]
          ]
        }
      },
      {
        type = "metric", x = 12, y = 15, width = 12, height = 6
        properties = {
          title  = "Container CPU use (%)"
          region = local.region
          view   = "timeSeries"
          stat   = "Average"
          period = 60
          metrics = [
            ["AWS/ECS", "CPUUtilization", "ClusterName", aws_ecs_cluster.main.name, "ServiceName", aws_ecs_service.api.name],
            ["AWS/ECS", "CPUUtilization", "ClusterName", aws_ecs_cluster.main.name, "ServiceName", aws_ecs_service.worker.name]
          ]
        }
      }
    ]
  })
}
