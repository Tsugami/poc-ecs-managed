variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "cluster_name" {
  description = "ECS cluster name"
  type        = string
  default     = "ecs-managed-cluster"
}

variable "app_name" {
  description = "Application name"
  type        = string
  default     = "nginx-app"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "dev"
}

variable "monitoring" {
  description = "Monitoring level for managed instances (BASIC or DETAILED)"
  type        = string
  default     = "BASIC"
}

variable "capacity_option_type" {
  description = "EC2 capacity type (ON_DEMAND or SPOT)"
  type        = string
  default     = "ON_DEMAND"
}

variable "vcpu_count_min" {
  description = "Minimum vCPU count for instance selection"
  type        = number
  default     = 1
}

variable "vcpu_count_max" {
  description = "Maximum vCPU count for instance selection"
  type        = number
  default     = 4
}

variable "memory_mib_min" {
  description = "Minimum memory in MiB for instance selection"
  type        = number
  default     = 512
}

variable "memory_mib_max" {
  description = "Maximum memory in MiB for instance selection"
  type        = number
  default     = 4096
}

variable "storage_size_gib" {
  description = "Root volume size in GiB for managed instances"
  type        = number
  default     = 30
}
