# Three-tier VPC across N availability zones.
#
#   public   /24 per AZ  ALB and NAT gateways only
#   private  /20 per AZ  EKS nodes and pods (VPC CNI gives pods VPC IPs, hence
#                        the larger range)
#   database /24 per AZ  RDS and ElastiCache; no route to the internet at all
#
# Pods reach AWS APIs through VPC endpoints where configured (S3 gateway
# endpoint always; interface endpoints per environment, a cost trade-off),
# otherwise through the NAT gateway(s).

data "aws_availability_zones" "available" {
  #checkov:skip=CKV_AWS_394:Only the first az_count zones are used (slice below), and AZ names sort alphabetically, so a newly added zone does not change the set.
  state = "available"
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  private_subnets  = [for i, _ in local.azs : cidrsubnet(var.cidr, 4, i)]      # 10.0.0.0/20, 10.0.16.0/20, ...
  public_subnets   = [for i, _ in local.azs : cidrsubnet(var.cidr, 8, 48 + i)] # 10.0.48.0/24, ...
  database_subnets = [for i, _ in local.azs : cidrsubnet(var.cidr, 8, 52 + i)] # 10.0.52.0/24, ...
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.9"

  name = var.name
  cidr = var.cidr
  azs  = local.azs

  private_subnets  = local.private_subnets
  public_subnets   = local.public_subnets
  database_subnets = local.database_subnets

  create_database_subnet_group       = true
  create_database_subnet_route_table = true # isolated: no NAT route

  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway
  one_nat_gateway_per_az = !var.single_nat_gateway

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Lock down the default security group (no rules).
  manage_default_security_group = true

  enable_flow_log                                 = true
  create_flow_log_cloudwatch_log_group            = true
  create_flow_log_cloudwatch_iam_role             = true
  flow_log_max_aggregation_interval               = 60
  flow_log_cloudwatch_log_group_retention_in_days = var.log_retention_days

  # Subnet discovery for the AWS Load Balancer Controller.
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }

  tags = var.tags
}

# --- VPC endpoints -------------------------------------------------------------

resource "aws_security_group" "endpoints" {
  #checkov:skip=CKV2_AWS_5:Attached to the interface endpoints through the vpc-endpoints module (module.endpoints), which Checkov cannot follow.
  count = length(var.interface_endpoints) > 0 ? 1 : 0

  name_prefix = "${var.name}-vpce-"
  description = "HTTPS from inside the VPC to interface endpoints"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description = "HTTPS from VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.cidr]
  }

  tags = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

module "endpoints" {
  source  = "terraform-aws-modules/vpc/aws//modules/vpc-endpoints"
  version = "~> 6.9"

  vpc_id             = module.vpc.vpc_id
  subnet_ids         = module.vpc.private_subnets
  security_group_ids = aws_security_group.endpoints[*].id

  endpoints = merge(
    {
      # Gateway endpoint: free, and keeps ECR layer pulls (served from S3)
      # off the NAT gateway.
      s3 = {
        service         = "s3"
        service_type    = "Gateway"
        route_table_ids = concat(module.vpc.private_route_table_ids, module.vpc.database_route_table_ids)
        tags            = { Name = "${var.name}-s3" }
      }
    },
    {
      for svc in var.interface_endpoints : replace(svc, ".", "_") => {
        service             = svc
        private_dns_enabled = true
        tags                = { Name = "${var.name}-${svc}" }
      }
    }
  )

  tags = var.tags
}
