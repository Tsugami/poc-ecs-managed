output "cluster_name" {
  description = "ECS cluster name"
  value       = module.cluster.cluster_name
}

output "cluster_arn" {
  description = "ECS cluster ARN"
  value       = module.cluster.cluster_arn
}

output "service_name" {
  description = "ECS service name"
  value       = module.app.service_name
}

output "service_arn" {
  description = "ECS service ARN"
  value       = module.app.service_arn
}

output "log_group_name" {
  description = "CloudWatch log group for the app"
  value       = module.app.log_group_name
}

output "task_definition_arn" {
  description = "ECS task definition ARN"
  value       = module.app.task_definition_arn
}

output "ecr_repository_url" {
  description = "ECR repository URL — push nginx here before deploying"
  value       = module.app.ecr_repository_url
}
