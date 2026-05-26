locals {
  _assume_raw = file("${path.module}/policies/task_assume_role_policy.json")
  task_assume_role_policy = replace(
    local._assume_raw,
    "{{ACCOUNT_ID}}", var.account_id
  )

  _execution_raw = file("${path.module}/policies/task_execution_policy.json")
  task_execution_policy = replace(
    replace(
      replace(
        local._execution_raw,
        "{{APP_NAME}}", var.app_name
      ),
      "{{AWS_REGION}}", var.aws_region
    ),
    "{{ACCOUNT_ID}}", var.account_id
  )

  _task_role_raw = file("${path.module}/policies/task_role_policy.json")
  task_role_policy = replace(
    replace(
      replace(
        local._task_role_raw,
        "{{APP_NAME}}", var.app_name
      ),
      "{{AWS_REGION}}", var.aws_region
    ),
    "{{ACCOUNT_ID}}", var.account_id
  )

  create_task_execution_role = var.task_execution_role_arn == ""
  create_task_role           = var.task_role_arn == ""

  effective_task_execution_role_arn = local.create_task_execution_role ? aws_iam_role.task_execution[0].arn : var.task_execution_role_arn
  effective_task_role_arn           = local.create_task_role ? aws_iam_role.task[0].arn : var.task_role_arn
}

resource "aws_ecr_repository" "app" {
  name                 = var.app_name
  image_tag_mutability = "MUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = {
    Name        = var.app_name
    Environment = var.environment
  }
}

resource "aws_cloudwatch_log_group" "app" {
  name              = "/ecs/${var.app_name}"
  retention_in_days = 7

  tags = {
    Name        = "/ecs/${var.app_name}"
    Environment = var.environment
    App         = var.app_name
  }
}

# awsvpc tasks get their own ENI — separate SG from the host instance SG
resource "aws_security_group" "task" {
  name        = "${var.app_name}-task-sg"
  description = "SG for ${var.app_name} task ENIs - outbound only"
  vpc_id      = var.vpc_id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound (CloudWatch, ECR, Docker Hub)"
  }

  tags = {
    Name        = "${var.app_name}-task-sg"
    Environment = var.environment
  }
}

resource "aws_iam_role" "task_execution" {
  count              = local.create_task_execution_role ? 1 : 0
  name               = "${var.app_name}-task-execution-role"
  assume_role_policy = local.task_assume_role_policy

  tags = {
    Name        = "${var.app_name}-task-execution-role"
    Environment = var.environment
  }
}

resource "aws_iam_role_policy" "task_execution" {
  count  = local.create_task_execution_role ? 1 : 0
  name   = "${var.app_name}-task-execution-policy"
  role   = aws_iam_role.task_execution[0].id
  policy = local.task_execution_policy
}

resource "aws_iam_role" "task" {
  count              = local.create_task_role ? 1 : 0
  name               = "${var.app_name}-task-role"
  assume_role_policy = local.task_assume_role_policy

  tags = {
    Name        = "${var.app_name}-task-role"
    Environment = var.environment
  }
}

resource "aws_iam_role_policy" "task" {
  count  = local.create_task_role ? 1 : 0
  name   = "${var.app_name}-task-policy"
  role   = aws_iam_role.task[0].id
  policy = local.task_role_policy
}

resource "aws_ecs_task_definition" "app" {
  family                   = var.app_name
  network_mode             = "awsvpc"
  requires_compatibilities = ["EC2"]
  cpu                      = var.task_cpu
  memory                   = var.task_memory

  execution_role_arn = local.effective_task_execution_role_arn
  task_role_arn      = local.effective_task_role_arn

  container_definitions = jsonencode([
    {
      name      = var.app_name
      image     = "${aws_ecr_repository.app.repository_url}:latest"
      essential = true
      cpu       = 0
      memory    = var.task_memory

      portMappings = [
        {
          containerPort = 80
          hostPort      = 80
          protocol      = "tcp"
        }
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.app.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "ecs"
          "awslogs-create-group"  = "true"
        }
      }
    }
  ])

  tags = {
    Name        = var.app_name
    Environment = var.environment
  }
}

resource "aws_ecs_service" "app" {
  name            = var.app_name
  cluster         = var.cluster_id
  task_definition = aws_ecs_task_definition.app.arn
  desired_count   = var.desired_count

  capacity_provider_strategy {
    capacity_provider = var.capacity_provider_name
    base              = 1
    weight            = 100
  }

  network_configuration {
    subnets         = var.subnet_ids
    security_groups = [aws_security_group.task.id]
    # assign_public_ip is Fargate-only — not valid for managed instances
  }

  force_new_deployment = true

  lifecycle {
    ignore_changes = []
  }

  depends_on = [
    aws_iam_role_policy.task_execution,  # empty list when role is external — no-op
    aws_cloudwatch_log_group.app,
  ]

  tags = {
    Name        = var.app_name
    Environment = var.environment
  }
}
