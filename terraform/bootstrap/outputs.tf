output "state_bucket" {
  description = "Pass this to every other root as -backend-config=\"bucket=<value>\""
  value       = aws_s3_bucket.state.id
}
