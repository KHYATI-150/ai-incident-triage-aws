# Day 11: run the worker as a second ECS service.
# Sits in the infra folder next to main.tf and ecs.tf.

data "aws_ecr_repository" "worker" {
  name = "orders-worker"
}

resource "aws_cloudwatch_log_group" "worker" {
  name              = "/ecs/orders-worker"
  retention_in_days = 1
}

# The worker takes no incoming traffic at all: no ingress rules
resource "aws_security_group" "worker_tasks" {
  name        = "orders-worker-tasks-sg"
  description = "Worker containers: outbound only, nothing can connect in"
  vpc_id      = data.aws_vpc.default.id

  egress {
    description = "Allow all outbound (pull image, reach SQS and DynamoDB, send logs)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Task role: only what the worker's code needs, on only these two resources
resource "aws_iam_role" "worker_task" {
  name               = "orders-worker-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy" "worker_task" {
  name = "read-queue-write-table"
  role = aws_iam_role.worker_task.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
        Resource = aws_sqs_queue.orders.arn
      },
      {
        Effect   = "Allow"
        Action   = ["dynamodb:PutItem"]
        Resource = aws_dynamodb_table.orders.arn
      }
    ]
  })
}

resource "aws_ecs_task_definition" "worker" {
  family                   = "orders-worker"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = 256
  memory                   = 512
  execution_role_arn       = aws_iam_role.api_execution.arn
  task_role_arn            = aws_iam_role.worker_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([{
    name      = "worker"
    image     = "${data.aws_ecr_repository.worker.repository_url}:latest"
    essential = true

    environment = [
      { name = "QUEUE_URL", value = aws_sqs_queue.orders.id },
      { name = "TABLE_NAME", value = aws_dynamodb_table.orders.name },
      { name = "AWS_DEFAULT_REGION", value = "ap-southeast-2" }
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.worker.name
        awslogs-region        = "ap-southeast-2"
        awslogs-stream-prefix = "worker"
      }
    }
  }])
}

resource "aws_ecs_service" "worker" {
  name            = "orders-worker"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.worker.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = data.aws_subnets.default.ids
    security_groups  = [aws_security_group.worker_tasks.id]
    assign_public_ip = true # needed to pull the image without a paid NAT gateway
  }
}
