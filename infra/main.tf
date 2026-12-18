terraform {
  required_version = ">= 1.10"
  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 6.0" }
    random = { source = "hashicorp/random", version = "~> 3.6" }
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
