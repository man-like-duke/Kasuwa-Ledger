module "network" {
  source = "../../modules/network"

  name               = var.instance_name
  vpc_cidr           = var.vpc_cidr
  public_subnet_cidr = var.public_subnet_cidr
  project_tag_value  = var.project_tag_value
}

module "security" {
  source = "../../modules/security"

  name              = var.instance_name
  vpc_id            = module.network.vpc_id
  project_tag_value = var.project_tag_value
}

module "compute" {
  source = "../../modules/compute"

  instance_name          = var.instance_name
  ami_ssm_parameter      = var.ami_ssm_parameter
  instance_type          = var.instance_type
  subnet_id              = module.network.public_subnet_id
  security_group_ids     = [module.security.security_group_id]
  backups_bucket_name    = var.backups_bucket_name
  domain_name            = var.domain_name
  duckdns_parameter_name = var.duckdns_parameter_name
  root_volume_size_gb    = var.root_volume_size_gb
  project_tag_value      = var.project_tag_value
}
