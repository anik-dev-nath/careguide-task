output "app_url" {
  description = "Public URL of the service"
  value       = "http://${aws_eip.app.public_ip}"
}

output "instance_id" {
  description = "EC2 instance id"
  value       = aws_instance.app.id
}

output "log_group" {
  description = "CloudWatch Logs group carrying container output"
  value       = aws_cloudwatch_log_group.app.name
}

output "security_group_id" {
  description = "Security group attached to the instance"
  value       = aws_security_group.app.id
}
