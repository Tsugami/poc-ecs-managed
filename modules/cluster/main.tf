data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

data "aws_route_tables" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

locals {
  instance_assume_role_policy = file("${path.module}/policies/instance_assume_role_policy.json")

  infrastructure_assume_role_policy = replace(
    file("${path.module}/policies/infrastructure_assume_role_policy.json"),
    "{{ACCOUNT_ID}}", var.account_id
  )

  instance_role_policy = replace(
    replace(
      replace(
        file("${path.module}/policies/instance_role_policy.json"),
        "{{CLUSTER_NAME}}", var.cluster_name
      ),
      "{{AWS_REGION}}", var.aws_region
    ),
    "{{ACCOUNT_ID}}", var.account_id
  )

  create_infrastructure_role = var.infrastructure_role_arn == ""
  create_ec2_role            = var.ec2_instance_role_arn == ""

  effective_infrastructure_role_arn  = local.create_infrastructure_role ? aws_iam_role.infrastructure[0].arn : var.infrastructure_role_arn
  effective_ec2_instance_profile_arn = local.create_ec2_role ? aws_iam_instance_profile.ec2[0].arn : var.ec2_instance_profile_arn
}

# ── Cluster ───────────────────────────────────────────────────────────────────

resource "aws_ecs_cluster" "this" {
  name = var.cluster_name

  setting {
    name  = "containerInsights"
    value = "enabled"
  }

  tags = {
    Name        = var.cluster_name
    Environment = var.environment
  }
}

resource "aws_cloudwatch_log_group" "cluster" {
  name              = "/ecs/${var.cluster_name}"
  retention_in_days = 7

  tags = {
    Name        = "/ecs/${var.cluster_name}"
    Environment = var.environment
  }
}

# ── IAM — Infrastructure Role (ECS manages instances on your behalf) ──────────

resource "aws_iam_role" "infrastructure" {
  count              = local.create_infrastructure_role ? 1 : 0
  name               = "${var.cluster_name}-ecs-infrastructure-role"
  assume_role_policy = local.infrastructure_assume_role_policy

  tags = {
    Name        = "${var.cluster_name}-ecs-infrastructure-role"
    Environment = var.environment
  }
}

resource "aws_iam_role_policy_attachment" "infrastructure_managed_instances" {
  count      = local.create_infrastructure_role ? 1 : 0
  role       = aws_iam_role.infrastructure[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonECSInfrastructureRolePolicyForManagedInstances"
}

resource "aws_iam_role_policy" "infrastructure_passrole" {
  count = local.create_infrastructure_role ? 1 : 0
  name  = "${var.cluster_name}-infrastructure-passrole-policy"
  role  = aws_iam_role.infrastructure[0].id
  policy = replace(
    replace(
      file("${path.module}/policies/infrastructure_passrole_policy.json"),
      "{{ACCOUNT_ID}}", var.account_id
    ),
    "{{CLUSTER_NAME}}", var.cluster_name
  )
}

# ── IAM — Instance Profile (runs on each managed EC2 instance) ────────────────

resource "aws_iam_role" "ec2_instance" {
  count              = local.create_ec2_role ? 1 : 0
  name               = "${var.cluster_name}-ec2-instance-role"
  assume_role_policy = local.instance_assume_role_policy

  tags = {
    Name        = "${var.cluster_name}-ec2-instance-role"
    Environment = var.environment
  }
}

resource "aws_iam_role_policy" "ec2_instance" {
  count  = local.create_ec2_role ? 1 : 0
  name   = "${var.cluster_name}-ec2-instance-policy"
  role   = aws_iam_role.ec2_instance[0].id
  policy = local.instance_role_policy
}

resource "aws_iam_role_policy_attachment" "ssm_managed_instance" {
  count      = local.create_ec2_role ? 1 : 0
  role       = aws_iam_role.ec2_instance[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2" {
  count = local.create_ec2_role ? 1 : 0
  name  = "${var.cluster_name}-ec2-instance-profile"
  role  = aws_iam_role.ec2_instance[0].name

  tags = {
    Name        = "${var.cluster_name}-ec2-instance-profile"
    Environment = var.environment
  }
}

# ── Security Group for managed instances ─────────────────────────────────────

resource "aws_security_group" "managed_instances" {
  name        = "${var.cluster_name}-managed-instances-sg"
  description = "SG for ${var.cluster_name} ECS managed instances - outbound only"
  vpc_id      = data.aws_vpc.default.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound (Docker Hub, ECR, CloudWatch, SSM)"
  }

  tags = {
    Name        = "${var.cluster_name}-managed-instances-sg"
    Environment = var.environment
  }
}

# ── ECS Managed Instances Capacity Provider ───────────────────────────────────
#
# Note: AWS requires a two-step apply on first deploy.
# Step 1: terraform apply -target=module.cluster (creates cluster + IAM + SG)
# Step 2: terraform apply (creates capacity provider)

resource "aws_ecs_capacity_provider" "this" {
  name    = "mi-cp-${var.cluster_name}"
  cluster = aws_ecs_cluster.this.name

  managed_instances_provider {
    infrastructure_role_arn = local.effective_infrastructure_role_arn
    propagate_tags          = "CAPACITY_PROVIDER"

    instance_launch_template {
      ec2_instance_profile_arn = local.effective_ec2_instance_profile_arn
      monitoring               = var.monitoring
      capacity_option_type     = var.capacity_option_type

      instance_requirements {
        vcpu_count {
          min = var.vcpu_count_min
          max = var.vcpu_count_max
        }
        memory_mib {
          min = var.memory_mib_min
          max = var.memory_mib_max
        }
      }

      network_configuration {
        subnets         = data.aws_subnets.default.ids
        security_groups = [aws_security_group.managed_instances.id]
      }

      storage_configuration {
        storage_size_gib = var.storage_size_gib
      }
    }
  }

  tags = {
    Name        = "mi-cp-${var.cluster_name}"
    Environment = var.environment
  }

  depends_on = [
    aws_iam_role_policy_attachment.infrastructure_managed_instances,
    aws_iam_instance_profile.ec2,
  ]
}

# ── VPC Endpoints (managed instances have no public IP — need private connectivity) ──

resource "aws_security_group" "vpc_endpoints" {
  name        = "${var.cluster_name}-endpoints-sg"
  description = "Allow HTTPS from VPC for AWS service endpoints"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [data.aws_vpc.default.cidr_block]
    description = "HTTPS from VPC CIDR"
  }

  tags = {
    Name        = "${var.cluster_name}-endpoints-sg"
    Environment = var.environment
  }
}

locals {
  interface_endpoints = toset([
    "logs",
    "ecs",
    "ecs-agent",
    "ecs-telemetry",
    "ecr.api",
    "ecr.dkr",
    "ssm",
    "ssmmessages",
    "ec2messages",
  ])
}

resource "aws_vpc_endpoint" "interface" {
  for_each = local.interface_endpoints

  vpc_id              = data.aws_vpc.default.id
  service_name        = "com.amazonaws.${var.aws_region}.${each.key}"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = data.aws_subnets.default.ids
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true

  tags = {
    Name        = "${var.cluster_name}-${each.key}-endpoint"
    Environment = var.environment
  }
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = data.aws_vpc.default.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = data.aws_route_tables.default.ids

  tags = {
    Name        = "${var.cluster_name}-s3-endpoint"
    Environment = var.environment
  }
}

resource "aws_ecs_cluster_capacity_providers" "this" {
  cluster_name = aws_ecs_cluster.this.name

  capacity_providers = [
    aws_ecs_capacity_provider.this.name,
    "FARGATE",
    "FARGATE_SPOT",
  ]

  default_capacity_provider_strategy {
    base              = 1
    weight            = 100
    capacity_provider = aws_ecs_capacity_provider.this.name
  }
}
