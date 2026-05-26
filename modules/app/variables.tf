variable "app_name" {
  description = "Application name"
  type        = string
}

variable "cluster_id" {
  description = "ECS cluster ID"
  type        = string
}

variable "cluster_name" {
  description = "ECS cluster name"
  type        = string
}

variable "capacity_provider_name" {
  description = "ECS capacity provider name to use for this service"
  type        = string
}

variable "vpc_id" {
  description = "VPC ID for task ENI security group"
  type        = string
}

variable "subnet_ids" {
  description = "Subnet IDs for awsvpc task ENI placement"
  type        = list(string)
}

variable "aws_region" {
  description = "AWS region"
  type        = string
}

variable "account_id" {
  description = "AWS account ID"
  type        = string
}

variable "environment" {
  description = "Environment name"
  type        = string
}

variable "task_cpu" {
  description = "Task CPU units (shared across all containers)"
  type        = number
  default     = 256
}

variable "task_memory" {
  description = "Task memory in MiB"
  type        = number
  default     = 256
}

variable "desired_count" {
  description = "Number of task instances"
  type        = number
  default     = 1
}

variable "task_execution_role_arn" {
  description = "ARN of an existing IAM role for ECS task execution. When set, no role is created and the module attaches no policies to it."
  type        = string
  default     = ""
}

variable "task_role_arn" {
  description = "ARN of an existing IAM role for ECS tasks. When set, no role is created and the module attaches no policies to it."
  type        = string
  default     = ""
}
