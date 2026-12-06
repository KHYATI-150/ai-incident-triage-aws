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
  region = "ap-southeast-2" # Sydney: the region your account is locked to
}

# Private registry that stores your API container image.
# This lives in its own folder so it is NOT destroyed with the rest of the project:
# keeping one small image costs almost nothing and saves re-uploading every session.
resource "aws_ecr_repository" "orders_api" {
  name                 = "orders-api"
  image_tag_mutability = "MUTABLE"
  force_delete         = true # lets terraform destroy work even if images are inside

  image_scanning_configuration {
    scan_on_push = true # AWS scans each pushed image for known vulnerabilities
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

# Keep only the 5 newest images so storage never grows
resource "aws_ecr_lifecycle_policy" "keep_recent" {
  repository = aws_ecr_repository.orders_api.name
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

output "ecr_repository_url" {
  value = aws_ecr_repository.orders_api.repository_url
}
