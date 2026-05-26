variable "cluster_name" {
  description = "ECS cluster name"
  type        = string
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

variable "monitoring" {
  description = "Monitoring level for managed instances (BASIC or DETAILED)"
  type        = string
  default     = "BASIC"

  validation {
    condition     = contains(["BASIC", "DETAILED"], var.monitoring)
    error_message = "monitoring must be 'BASIC' or 'DETAILED'"
  }
}

variable "capacity_option_type" {
  description = "EC2 capacity type for managed instances (ON_DEMAND or SPOT)"
  type        = string
  default     = "ON_DEMAND"

  validation {
    condition     = contains(["ON_DEMAND", "SPOT"], var.capacity_option_type)
    error_message = "capacity_option_type must be 'ON_DEMAND' or 'SPOT'"
  }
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

variable "infrastructure_role_arn" {
  description = "ARN of an existing IAM role for ECS infrastructure management. When set, no role is created and the module attaches no policies to it."
  type        = string
  default     = ""
}

variable "ec2_instance_role_arn" {
  description = "ARN of an existing IAM role for EC2 managed instances. When set, ec2_instance_profile_arn must also be provided."
  type        = string
  default     = ""
}

variable "ec2_instance_profile_arn" {
  description = "ARN of an existing IAM instance profile for EC2 managed instances. Required when ec2_instance_role_arn is set."
  type        = string
  default     = ""
}
