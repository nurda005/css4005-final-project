variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }

data "aws_availability_zones" "az" { state = "available" }

locals {
  azs  = slice(data.aws_availability_zones.az.names, 0, 2)
  tier = { public = 0, app = 10, db = 20 }
  subnets = merge([for t, off in local.tier : {
    for i, az in local.azs : "${t}-${i}" => {
      tier = t
      az   = az
      cidr = cidrsubnet(var.vpc_cidr, 8, off + i)
    }
  }]...)
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = true
  tags                 = { Name = "${var.prefix}-vpc" }
}

resource "aws_subnet" "this" {
  for_each          = local.subnets
  vpc_id            = aws_vpc.this.id
  cidr_block        = each.value.cidr
  availability_zone = each.value.az
  tags              = { Name = "${var.prefix}-${each.key}" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.prefix}-igw" }
}

# Один NAT на обе зоны: дешевле, но это единая точка отказа (описать в ADR)
resource "aws_eip" "nat" {
  domain = "vpc"
  tags   = { Name = "${var.prefix}-nat-ip" }
}

resource "aws_nat_gateway" "this" {
  allocation_id = aws_eip.nat.id
  subnet_id     = aws_subnet.this["public-0"].id
  tags          = { Name = "${var.prefix}-nat" }
  depends_on    = [aws_internet_gateway.this]
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.this.id
  }
  tags = { Name = "${var.prefix}-rt-public" }
}

resource "aws_route_table" "private" {
  vpc_id = aws_vpc.this.id
  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.this.id
  }
  tags = { Name = "${var.prefix}-rt-private" }
}

resource "aws_route_table_association" "this" {
  for_each       = local.subnets
  subnet_id      = aws_subnet.this[each.key].id
  route_table_id = each.value.tier == "public" ? aws_route_table.public.id : aws_route_table.private.id
}

resource "aws_vpc_endpoint" "s3" {
  vpc_id          = aws_vpc.this.id
  service_name    = "com.amazonaws.${var.region}.s3"
  route_table_ids = [aws_route_table.private.id]
  tags            = { Name = "${var.prefix}-s3-endpoint" }
}

# Второй слой защиты для подсетей БД (NACL не помнит соединения)
resource "aws_network_acl" "db" {
  vpc_id     = aws_vpc.this.id
  subnet_ids = [for k, s in aws_subnet.this : s.id if local.subnets[k].tier == "db"]
  tags       = { Name = "${var.prefix}-nacl-db" }
}

locals {
  app_cidrs = [for k, s in local.subnets : s.cidr if s.tier == "app"]
  db_cidrs  = [for k, s in local.subnets : s.cidr if s.tier == "db"]
  db_ports  = [5432, 8123, 9000]
  allow_app = [for p in setproduct(local.app_cidrs, local.db_ports) : { cidr = p[0], port = p[1] }]
}

resource "aws_network_acl_rule" "app_to_db" {
  count          = length(local.allow_app)
  network_acl_id = aws_network_acl.db.id
  rule_number    = 100 + count.index
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = local.allow_app[count.index].cidr
  from_port      = local.allow_app[count.index].port
  to_port        = local.allow_app[count.index].port
}

resource "aws_network_acl_rule" "db_to_db" {
  count          = length(local.db_cidrs)
  network_acl_id = aws_network_acl.db.id
  rule_number    = 150 + count.index
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = local.db_cidrs[count.index]
}

resource "aws_network_acl_rule" "deny_db_ports" {
  count          = length(local.db_ports)
  network_acl_id = aws_network_acl.db.id
  rule_number    = 200 + count.index
  protocol       = "tcp"
  rule_action    = "deny"
  cidr_block     = "0.0.0.0/0"
  from_port      = local.db_ports[count.index]
  to_port        = local.db_ports[count.index]
}

# Ответы на исходящие запросы через NAT (обновления, AWS API)
resource "aws_network_acl_rule" "return_traffic" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 300
  protocol       = "tcp"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
  from_port      = 1024
  to_port        = 65535
}

resource "aws_network_acl_rule" "out" {
  network_acl_id = aws_network_acl.db.id
  rule_number    = 100
  egress         = true
  protocol       = "-1"
  rule_action    = "allow"
  cidr_block     = "0.0.0.0/0"
}

output "vpc_id" { value = aws_vpc.this.id }
output "subnet_ids" { value = { for k, s in aws_subnet.this : k => s.id } }
