variable "app_name" {
  description = "Container and ECR repository name, also the App tag deploys match on"
  type        = string
}

variable "environment" {
  description = "Environment name, used in tags, the log group and APP_ENV"
  type        = string
}

variable "region" {
  description = "AWS region"
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.micro"
}

variable "allowed_http_cidr" {
  description = "CIDR allowed to reach port 80"
  type        = string
  default     = "0.0.0.0/0"
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention for the container log group"
  type        = number
  default     = 7
}

variable "root_volume_size" {
  description = "Root EBS volume size in GiB"
  type        = number
  default     = 8
}

variable "log_level" {
  description = "LOG_LEVEL the container runs with"
  type        = string
  default     = "info"
}

variable "ecr_repository_url" {
  description = "ECR repository URL images are pulled from"
  type        = string
}

variable "ecr_repository_arn" {
  description = "ECR repository ARN the instance may pull from"
  type        = string
}

variable "initial_image_tag" {
  description = "Image tag to deploy on first boot. Empty means the instance waits for a deploy."
  type        = string
  default     = ""
}
