output "cluster_id" {
  description = "ECS cluster ID"
  value       = aws_ecs_cluster.this.id
}

output "cluster_arn" {
  description = "ECS cluster ARN"
  value       = aws_ecs_cluster.this.arn
}

output "cluster_name" {
  description = "ECS cluster name"
  value       = aws_ecs_cluster.this.name
}

output "capacity_provider_name" {
  description = "ECS managed instances capacity provider name (mi-cp-<cluster>)"
  value       = aws_ecs_capacity_provider.this.name
}

output "vpc_id" {
  description = "VPC ID (default VPC)"
  value       = data.aws_vpc.default.id
}

output "subnet_ids" {
  description = "Subnet IDs from default VPC"
  value       = data.aws_subnets.default.ids
}

output "log_group_name" {
  description = "CloudWatch log group for the cluster"
  value       = aws_cloudwatch_log_group.cluster.name
}

output "infrastructure_role_arn" {
  description = "IAM infrastructure role ARN used by ECS to manage instances"
  value       = local.effective_infrastructure_role_arn
}

output "instance_profile_arn" {
  description = "EC2 instance profile ARN applied to managed instances"
  value       = local.effective_ec2_instance_profile_arn
}
