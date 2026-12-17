output "ecr_repository_url" {
  description = "Set as the ECR_REPOSITORY repo variable"
  value       = aws_ecr_repository.app.repository_url
}

output "ci_push_role_arn" {
  description = "Set as the AWS_PUSH_ROLE_ARN repo variable"
  value       = aws_iam_role.ci_push.arn
}

output "ci_deploy_role_arn" {
  description = "Set as the AWS_DEPLOY_ROLE_ARN variable on each environment"
  value       = aws_iam_role.ci_deploy.arn
}
