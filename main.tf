data "aws_caller_identity" "current" {}

module "cluster" {
  source = "./modules/cluster"

  cluster_name         = var.cluster_name
  aws_region           = var.aws_region
  account_id           = data.aws_caller_identity.current.account_id
  environment          = var.environment
  monitoring           = var.monitoring
  capacity_option_type = var.capacity_option_type
  vcpu_count_min       = var.vcpu_count_min
  vcpu_count_max       = var.vcpu_count_max
  memory_mib_min       = var.memory_mib_min
  memory_mib_max       = var.memory_mib_max
  storage_size_gib     = var.storage_size_gib
}

module "app" {
  source = "./modules/app"

  app_name               = var.app_name
  cluster_id             = module.cluster.cluster_id
  cluster_name           = module.cluster.cluster_name
  capacity_provider_name = module.cluster.capacity_provider_name
  vpc_id                 = module.cluster.vpc_id
  subnet_ids             = module.cluster.subnet_ids
  aws_region             = var.aws_region
  account_id             = data.aws_caller_identity.current.account_id
  environment            = var.environment
}
