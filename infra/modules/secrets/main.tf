terraform {
  required_providers {
    aws    = { source = "hashicorp/aws" }
    random = { source = "hashicorp/random" }
  }
}

variable "prefix" { type = string }

locals {
  names = toset(["db-admin", "db-app-rw", "db-app-ro", "db-replication", "clickhouse", "secret-key", "k3s-token"])
}

resource "random_password" "this" {
  for_each         = local.names
  length           = each.key == "secret-key" ? 48 : 20
  min_lower        = 1
  min_upper        = 1
  min_numeric      = 1
  min_special      = 1
  override_special = "-_"
}

resource "aws_secretsmanager_secret" "this" {
  for_each                = local.names
  name                    = "${var.prefix}/${each.key}"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "this" {
  for_each      = local.names
  secret_id     = aws_secretsmanager_secret.this[each.key].id
  secret_string = random_password.this[each.key].result
}

output "arns" { value = { for k, s in aws_secretsmanager_secret.this : k => s.arn } }
