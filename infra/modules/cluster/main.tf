variable "prefix" { type = string }
variable "region" { type = string }
variable "vpc_cidr" { type = string }
variable "bucket" { type = string }
variable "subnet_ids" { type = map(string) }
variable "sg_ids" { type = map(string) }
variable "target_group_arn" { type = string }
variable "instance_type" {
  type    = string
  default = "t3.small"
}

data "aws_caller_identity" "me" {}

data "aws_ssm_parameter" "ami" {
  name = "/aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id"
}

locals {
  server_ip = cidrhost(cidrsubnet(var.vpc_cidr, 8, 10), 10)
  ch_ip     = cidrhost(cidrsubnet(var.vpc_cidr, 8, 20), 20)
  registry  = "${data.aws_caller_identity.me.account_id}.dkr.ecr.${var.region}.amazonaws.com"
}

resource "aws_ecr_repository" "app" {
  name         = "${var.prefix}-app"
  force_delete = true
  image_scanning_configuration { scan_on_push = true }
}

resource "aws_iam_role" "node" {
  name = "${var.prefix}-k3s-node-role"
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
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy_attachment" "ecr" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_role_policy" "node" {
  name = "${var.prefix}-k3s-node-access"
  role = aws_iam_role.node.id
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
        Resource = "arn:aws:s3:::${var.bucket}/items/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject"]
        Resource = "arn:aws:s3:::${var.bucket}/deploy/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = "arn:aws:s3:::${var.bucket}"
      }
    ]
  })
}

resource "aws_iam_instance_profile" "node" {
  name = "${var.prefix}-k3s-node-profile"
  role = aws_iam_role.node.name
}

resource "aws_instance" "server" {
  ami                    = data.aws_ssm_parameter.ami.insecure_value
  instance_type          = var.instance_type
  subnet_id              = var.subnet_ids["app-0"]
  private_ip             = local.server_ip
  vpc_security_group_ids = [var.sg_ids["app"]]
  iam_instance_profile   = aws_iam_instance_profile.node.name

  user_data = templatefile("${path.module}/templates/k3s_server.sh.tftpl", {
    prefix    = var.prefix
    region    = var.region
    server_ip = local.server_ip
    ch_ip     = local.ch_ip
    registry  = local.registry
  })

  # hop limit 2: поды в контейнерах тоже должны получать роль узла
  metadata_options {
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  root_block_device {
    volume_size = 20
    volume_type = "gp3"
    encrypted   = true
  }

  lifecycle { ignore_changes = [user_data] }
  tags = { Name = "${var.prefix}-k3s-server" }
}

resource "aws_launch_template" "worker" {
  name_prefix            = "${var.prefix}-worker-"
  image_id               = data.aws_ssm_parameter.ami.insecure_value
  instance_type          = var.instance_type
  vpc_security_group_ids = [var.sg_ids["app"]]

  iam_instance_profile { name = aws_iam_instance_profile.node.name }

  user_data = base64encode(templatefile("${path.module}/templates/k3s_worker.sh.tftpl", {
    prefix    = var.prefix
    region    = var.region
    server_ip = local.server_ip
  }))

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 2
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size = 20
      volume_type = "gp3"
      encrypted   = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.prefix}-k3s-worker" }
  }
}

resource "aws_autoscaling_group" "worker" {
  name                      = "${var.prefix}-workers"
  min_size                  = 2
  max_size                  = 3
  desired_capacity          = 2
  vpc_zone_identifier       = [var.subnet_ids["app-0"], var.subnet_ids["app-1"]]
  target_group_arns         = [var.target_group_arn]
  health_check_type         = "ELB"
  health_check_grace_period = 300

  launch_template {
    id      = aws_launch_template.worker.id
    version = "$Latest"
  }
}

resource "aws_autoscaling_policy" "cpu" {
  name                   = "${var.prefix}-workers-cpu"
  autoscaling_group_name = aws_autoscaling_group.worker.name
  policy_type            = "TargetTrackingScaling"
  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 60
  }
}

output "server_id" { value = aws_instance.server.id }
output "ecr_repo" { value = aws_ecr_repository.app.repository_url }
output "asg_name" { value = aws_autoscaling_group.worker.name }
