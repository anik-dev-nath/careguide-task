output "app_url" {
  description = "Set as the APP_URL variable on the production GitHub environment"
  value       = module.app_host.app_url
}

output "instance_id" {
  description = "EC2 instance id"
  value       = module.app_host.instance_id
}

output "log_group" {
  description = "CloudWatch Logs group carrying container output"
  value       = module.app_host.log_group
}
