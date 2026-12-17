variable "region" {
  description = "AWS region"
  type        = string
  default     = "ap-south-1"
}

variable "project" {
  description = "Project tag"
  type        = string
  default     = "careguide-task"
}

variable "app_name" {
  description = "Application and ECR repository name"
  type        = string
  default     = "hello-devops"
}

variable "environment" {
  description = "Environment name"
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
}

variable "allowed_http_cidr" {
  description = "CIDR allowed to reach port 80"
  type        = string
}

variable "log_retention_days" {
  description = "CloudWatch Logs retention in days"
  type        = number
}

variable "log_level" {
  description = "LOG_LEVEL the container runs with"
  type        = string
}

variable "initial_image_tag" {
  description = "Image tag deployed on first boot. Empty means wait for a pipeline deploy."
  type        = string
  default     = ""
}
