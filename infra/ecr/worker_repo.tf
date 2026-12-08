# Second registry, for the worker image. Lives next to the API one in infra/ecr.
resource "aws_ecr_repository" "orders_worker" {
  name                 = "orders-worker"
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "keep_recent_worker" {
  repository = aws_ecr_repository.orders_worker.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep last 5 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 5
      }
      action = { type = "expire" }
    }]
  })
}

output "ecr_worker_repository_url" {
  value = aws_ecr_repository.orders_worker.repository_url
}
