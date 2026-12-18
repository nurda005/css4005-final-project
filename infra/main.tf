terraform {
  required_version = ">= 1.10"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 6.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
    tls    = { source = "hashicorp/tls", version = "~> 4.0" }
  }
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags { tags = { Project = var.prefix } }
}

variable "region" { type = string }
variable "prefix" { type = string }
variable "vpc_cidr" { type = string }

module "network" {
  source   = "./modules/network"
  prefix   = var.prefix
  region   = var.region
  vpc_cidr = var.vpc_cidr
}

module "security" {
  source = "./modules/security"
  prefix = var.prefix
  vpc_id = module.network.vpc_id
}

module "storage" {
  source = "./modules/storage"
  prefix = var.prefix
}

module "secrets" {
  source = "./modules/secrets"
  prefix = var.prefix
}

output "vpc_id" { value = module.network.vpc_id }
output "bucket" { value = module.storage.bucket }

module "database" {
  source     = "./modules/database"
  prefix     = var.prefix
  region     = var.region
  vpc_cidr   = var.vpc_cidr
  bucket     = module.storage.bucket
  subnet_ids = module.network.subnet_ids
  sg_ids     = module.security.sg_ids
}

output "db_ips" { value = module.database.ips }

module "lb" {
  source            = "./modules/lb"
  prefix            = var.prefix
  vpc_id            = module.network.vpc_id
  public_subnet_ids = [module.network.subnet_ids["public-0"], module.network.subnet_ids["public-1"]]
  alb_sg_id         = module.security.sg_ids["alb"]
}

module "cluster" {
  source           = "./modules/cluster"
  prefix           = var.prefix
  region           = var.region
  vpc_cidr         = var.vpc_cidr
  bucket           = module.storage.bucket
  subnet_ids       = module.network.subnet_ids
  sg_ids           = module.security.sg_ids
  target_group_arn = module.lb.tg_arn
}

output "alb_dns" { value = module.lb.alb_dns }
output "ecr_repo" { value = module.cluster.ecr_repo }

variable "alert_email" { type = string }

module "monitoring" {
  source         = "./modules/monitoring"
  prefix         = var.prefix
  region         = var.region
  asg_name       = module.cluster.asg_name
  alb_arn_suffix = module.lb.alb_arn_suffix
  tg_arn_suffix  = module.lb.tg_arn_suffix
  alert_email    = var.alert_email
}

variable "github_repo" { type = string }

module "cicd" {
  source      = "./modules/cicd"
  prefix      = var.prefix
  region      = var.region
  github_repo = var.github_repo
  bucket      = module.storage.bucket
  server_id   = module.cluster.server_id
}

output "github_role_arn" { value = module.cicd.role_arn }
