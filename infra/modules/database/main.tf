variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }
variable "bucket" { type = string }
variable "subnet_ids" { type = map(string) }
variable "sg_ids" { type = map(string) }
variable "instance_type" {
  type    = string
  default = "t3.small"
}

data "aws_caller_identity" "me" {}

data "aws_ssm_parameter" "ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

resource "aws_iam_role" "db" {
  name = "${var.prefix}-db-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "ec2.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.db.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "db" {
  name = "${var.prefix}-db-access"
  role = aws_iam_role.db.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = "arn:aws:secretsmanager:${var.region}:${data.aws_caller_identity.me.account_id}:secret:${var.prefix}/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:PutObject", "s3:GetObject"]
        Resource = "arn:aws:s3:::${var.bucket}/backups/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = "arn:aws:s3:::${var.bucket}"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "db" {
  name = "${var.prefix}-db-profile"
  role = aws_iam_role.db.name
}

locals {
  primary_ip = cidrhost(cidrsubnet(var.vpc_cidr, 8, 20), 10)
  replica_ip = cidrhost(cidrsubnet(var.vpc_cidr, 8, 21), 10)
  ch_ip      = cidrhost(cidrsubnet(var.vpc_cidr, 8, 20), 20)

  nodes = {
    pg-primary = { subnet = "db-0", ip = local.primary_ip, script = "pg_primary.sh.tftpl" }
    pg-replica = { subnet = "db-1", ip = local.replica_ip, script = "pg_replica.sh.tftpl" }
    clickhouse = { subnet = "db-0", ip = local.ch_ip, script = "clickhouse.sh.tftpl" }
  }
}

resource "aws_instance" "db" {
  for_each               = local.nodes
  ami                    = data.aws_ssm_parameter.ami.insecure_value
  instance_type          = var.instance_type
  subnet_id              = var.subnet_ids[each.value.subnet]
  private_ip             = each.value.ip
  vpc_security_group_ids = [var.sg_ids["db"]]
  iam_instance_profile   = aws_iam_instance_profile.db.name

  user_data = templatefile("${path.module}/templates/${each.value.script}", {
    prefix     = var.prefix
    region     = var.region
    bucket     = var.bucket
    primary_ip = local.primary_ip
    app_cidr   = cidrsubnet(var.vpc_cidr, 7, 5)
    db_cidr    = cidrsubnet(var.vpc_cidr, 7, 10)
    vpc_cidr   = var.vpc_cidr
  })

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted   = true
  }

  # Менять скрипт запуска = не пересоздавать машину и не терять данные БД
  lifecycle {
    ignore_changes = [user_data]
  }

  tags = { Name = "${var.prefix}-${each.key}" }
}

output "ips" { value = { for k, n in local.nodes : k => n.ip } }
