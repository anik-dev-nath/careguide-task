data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

locals {
  user_data = templatefile("${path.module}/user_data.sh.tftpl", {
    region            = var.region
    ecr_repo_url      = var.ecr_repository_url
    environment       = var.environment
    log_group         = aws_cloudwatch_log_group.app.name
    log_level         = var.log_level
    app_name          = var.app_name
    initial_image_tag = var.initial_image_tag
    # Passed as a value, not inlined in the template, so the script's own shell
    # variables are never seen by templatefile.
    deploy_script = file("${path.module}/../../../scripts/deploy-app.sh")
  })
}

resource "aws_instance" "app" {
  ami                    = data.aws_ssm_parameter.al2023.value
  instance_type          = var.instance_type
  subnet_id              = local.subnet_id
  vpc_security_group_ids = [aws_security_group.app.id]
  iam_instance_profile   = aws_iam_instance_profile.app.name
  user_data              = local.user_data

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
    # A container on the bridge network is one hop away, so this keeps the
    # instance credentials out of reach of anything running in Docker.
    http_put_response_hop_limit = 1
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = var.root_volume_size
    encrypted   = true
  }

  tags = {
    Name        = "${var.app_name}-${var.environment}"
    App         = var.app_name
    Environment = var.environment
  }

  # The SSM parameter tracks the newest AL2023 AMI, so without this every plan
  # after an AWS AMI release would want to replace a healthy instance.
  lifecycle {
    ignore_changes = [ami]
  }
}

# So APP_URL survives replacing the instance.
resource "aws_eip" "app" {
  instance = aws_instance.app.id
  domain   = "vpc"

  tags = {
    Name = "${var.app_name}-${var.environment}"
  }
}
