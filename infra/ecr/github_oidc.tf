# Lets GitHub Actions push images to ECR with short-lived credentials.
# No access keys are stored anywhere. Lives in infra/ecr because it should persist.

variable "github_repo" {
  type        = string
  default     = "KHYATI-150/ai-incident-triage-aws"
  description = "GitHub repository (owner/name, exact capitalisation) allowed to assume the role"
}

# GitHub gives repositories created since July 2026 an "immutable" subject that includes
# numeric IDs: repo:OWNER@OWNER_ID/REPO@REPO_ID:ref:refs/heads/main
# We trust that exact subject (and the older name-only form), and nothing else.
variable "github_owner_id" {
  type        = string
  description = "Numeric GitHub ID of the repository owner"
}

variable "github_repo_id" {
  type        = string
  description = "Numeric GitHub ID of the repository"
}

locals {
  github_owner  = split("/", var.github_repo)[0]
  github_name   = split("/", var.github_repo)[1]
  sub_name_only = "repo:${var.github_repo}:ref:refs/heads/main"
  sub_immutable = "repo:${local.github_owner}@${var.github_owner_id}/${local.github_name}@${var.github_repo_id}:ref:refs/heads/main"
}

resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1", "1c58a3a8518e8759bf075b76b750d4f2df264fcd"]
}

data "aws_iam_policy_document" "github_trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only workflows running on the main branch of this one repository
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [local.sub_immutable, local.sub_name_only]
    }
  }
}

resource "aws_iam_role" "github_ecr_push" {
  name                 = "github-actions-ecr-push"
  assume_role_policy   = data.aws_iam_policy_document.github_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "github_ecr_push" {
  name = "push-orders-images"
  role = aws_iam_role.github_ecr_push.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "LoginToEcr"
        Effect   = "Allow"
        Action   = ["ecr:GetAuthorizationToken"]
        Resource = "*" # this action cannot be limited to one repository
      },
      {
        Sid    = "PushToTheTwoOrdersRepositoriesOnly"
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage",
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer",
          "ecr:DescribeImages",
          "ecr:DescribeImageScanFindings"
        ]
        Resource = [
          aws_ecr_repository.orders_api.arn,
          aws_ecr_repository.orders_worker.arn
        ]
      }
    ]
  })
}

output "github_actions_role_arn" {
  value = aws_iam_role.github_ecr_push.arn
}
