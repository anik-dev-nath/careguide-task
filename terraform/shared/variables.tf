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
  description = "ECR repository name and the App tag deploys are scoped to"
  type        = string
  default     = "hello-devops"
}

variable "github_owner" {
  description = "GitHub owner the CI roles trust"
  type        = string
  default     = "anik-dev-nath"
}

variable "github_repo" {
  description = "GitHub repository the CI roles trust"
  type        = string
  default     = "careguide-task"
}

variable "image_retention_count" {
  description = "Number of images ECR keeps before expiring the oldest"
  type        = number
  default     = 30
}
