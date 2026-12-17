data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

locals {
  # sort() so a changed API response order does not move the instance.
  subnet_id = sort(data.aws_subnets.default.ids)[0]
}

resource "aws_security_group" "app" {
  name        = "${var.app_name}-${var.environment}"
  description = "Inbound HTTP for ${var.app_name} ${var.environment}"
  vpc_id      = data.aws_vpc.default.id

  tags = {
    Name = "${var.app_name}-${var.environment}"
  }
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  security_group_id = aws_security_group.app.id
  description       = "HTTP from the allowed range"
  cidr_ipv4         = var.allowed_http_cidr
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

# No port 22 rule anywhere. Shell access is SSM Session Manager, which is an
# outbound HTTPS connection from the instance.
resource "aws_vpc_security_group_egress_rule" "https" {
  security_group_id = aws_security_group.app.id
  description       = "ECR, SSM, CloudWatch and dnf"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

# The VPC resolver lives inside the VPC CIDR, so DNS does not need to leave it.
# Without these the instance resolves nothing and every HTTPS call above fails.
resource "aws_vpc_security_group_egress_rule" "dns_udp" {
  security_group_id = aws_security_group.app.id
  description       = "DNS to the VPC resolver"
  cidr_ipv4         = data.aws_vpc.default.cidr_block
  ip_protocol       = "udp"
  from_port         = 53
  to_port           = 53
}

resource "aws_vpc_security_group_egress_rule" "dns_tcp" {
  security_group_id = aws_security_group.app.id
  description       = "DNS to the VPC resolver, truncated responses"
  cidr_ipv4         = data.aws_vpc.default.cidr_block
  ip_protocol       = "tcp"
  from_port         = 53
  to_port           = 53
}
