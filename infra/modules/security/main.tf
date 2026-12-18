variable "prefix" { type = string }
variable "vpc_id" { type = string }

resource "aws_security_group" "this" {
  for_each    = toset(["alb", "app", "db"])
  name        = "${var.prefix}-${each.key}"
  description = "${each.key} tier"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.prefix}-${each.key}" }
}

locals {
  sg = { for k, v in aws_security_group.this : k => v.id }
  rules = {
    app_from_alb = { to = "app", from = "alb", proto = "tcp", port = 30080 }
    k8s_api      = { to = "app", from = "app", proto = "tcp", port = 6443 }
    flannel      = { to = "app", from = "app", proto = "udp", port = 8472 }
    kubelet      = { to = "app", from = "app", proto = "tcp", port = 10250 }
    pg_from_app  = { to = "db", from = "app", proto = "tcp", port = 5432 }
    pg_replica   = { to = "db", from = "db", proto = "tcp", port = 5432 }
    ch_http      = { to = "db", from = "app", proto = "tcp", port = 8123 }
    ch_native    = { to = "db", from = "app", proto = "tcp", port = 9000 }
  }
}

resource "aws_vpc_security_group_ingress_rule" "internal" {
  for_each                     = local.rules
  security_group_id            = local.sg[each.value.to]
  referenced_security_group_id = local.sg[each.value.from]
  ip_protocol                  = each.value.proto
  from_port                    = each.value.port
  to_port                      = each.value.port
  description                  = each.key
}

resource "aws_vpc_security_group_ingress_rule" "web" {
  for_each          = toset(["80", "443"])
  security_group_id = local.sg["alb"]
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = tonumber(each.key)
  to_port           = tonumber(each.key)
}

resource "aws_vpc_security_group_egress_rule" "alb" {
  security_group_id            = local.sg["alb"]
  referenced_security_group_id = local.sg["app"]
  ip_protocol                  = "tcp"
  from_port                    = 30080
  to_port                      = 30080
}

resource "aws_vpc_security_group_egress_rule" "out" {
  for_each          = toset(["app", "db"])
  security_group_id = local.sg[each.key]
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

output "sg_ids" { value = local.sg }
