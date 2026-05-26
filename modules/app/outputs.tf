output "service_name" {
  description = "ECS service name"
  value       = aws_ecs_service.app.name
}

output "service_arn" {
  description = "ECS service ARN"
  value       = aws_ecs_service.app.id
}

output "task_definition_arn" {
  description = "ECS task definition ARN"
  value       = aws_ecs_task_definition.app.arn
}

output "log_group_name" {
  description = "CloudWatch log group name"
  value       = aws_cloudwatch_log_group.app.name
}

output "task_execution_role_arn" {
  description = "IAM task execution role ARN"
  value       = local.effective_task_execution_role_arn
}

output "task_role_arn" {
  description = "IAM task role ARN"
  value       = local.effective_task_role_arn
}

output "task_security_group_id" {
  description = "Security group ID for task ENIs"
  value       = aws_security_group.task.id
}

output "ecr_repository_url" {
  description = "ECR repository URL for the app image"
  value       = aws_ecr_repository.app.repository_url
}
