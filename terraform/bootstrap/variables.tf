variable "region" {
  description = "AWS region for the state bucket"
  type        = string
  default     = "ap-south-1"
}

variable "project" {
  description = "Project tag and state bucket name prefix"
  type        = string
  default     = "careguide-task"
}
