# Read from the live repository rather than wiring the shared state in, so this
# root does not need the account id or a second backend configuration.
data "aws_ecr_repository" "app" {
  name = var.app_name
}

module "app_host" {
  source = "../../modules/app_host"

  app_name           = var.app_name
  environment        = var.environment
  region             = var.region
  instance_type      = var.instance_type
  allowed_http_cidr  = var.allowed_http_cidr
  log_retention_days = var.log_retention_days
  log_level          = var.log_level
  initial_image_tag  = var.initial_image_tag

  ecr_repository_url = data.aws_ecr_repository.app.repository_url
  ecr_repository_arn = data.aws_ecr_repository.app.arn
}
