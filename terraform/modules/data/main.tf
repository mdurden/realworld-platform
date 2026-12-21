# Data tier: RDS PostgreSQL (system of record) and ElastiCache Valkey (cache).
#
# Both live in the isolated database subnets and accept connections only from
# the EKS node security group. Credentials never pass through Git or CI:
#   - the RDS master password is generated and rotated by RDS itself and
#     stored in Secrets Manager (manage_master_user_password)
#   - the app secret (JWT signing key, cache URL, DB host) is generated here
#     and stored in Secrets Manager
# External Secrets Operator syncs both into a Kubernetes Secret.

# --- PostgreSQL ----------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# One customer-managed key for the data tier: RDS storage, Performance
# Insights, the RDS-managed master secret, the cache, and the app secret.
# Access is granted per principal with IAM (External Secrets gets Decrypt on
# this key only), and every use is logged in CloudTrail under one key.
resource "aws_kms_key" "data" {
  description             = "Conduit data tier ${var.name}"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  # Explicit key policy: the account administers the key, and access is then
  # granted per principal with IAM (the default policy, made visible in code).
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AccountAdministration"
      Effect    = "Allow"
      Principal = { AWS = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:root" }
      Action    = "kms:*"
      Resource  = "*"
    }]
  })
  tags = var.tags
}

resource "aws_kms_alias" "data" {
  name          = "alias/${var.name}-data"
  target_key_id = aws_kms_key.data.key_id
}

resource "aws_security_group" "db" {
  name_prefix = "${var.name}-db-"
  description = "PostgreSQL from EKS nodes"
  vpc_id      = var.vpc_id
  tags        = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "db" {
  for_each = var.allowed_security_groups

  security_group_id            = aws_security_group.db.id
  referenced_security_group_id = each.value
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
  description                  = "PostgreSQL from ${each.key}"
}

resource "aws_db_parameter_group" "this" {
  name_prefix = "${var.name}-pg16-"
  family      = "postgres16"
  description = "Conduit PostgreSQL 16"

  parameter {
    name  = "rds.force_ssl"
    value = "1"
    # What RDS reports for this parameter; "immediate" (the default) showed
    # as a change on every plan.
    apply_method = "pending-reboot"
  }

  # Statements slower than 500 ms are logged and exported to CloudWatch Logs.
  parameter {
    name  = "log_min_duration_statement"
    value = "500"
  }

  tags = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

data "aws_iam_policy_document" "rds_monitoring_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["monitoring.rds.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "rds_monitoring" {
  name_prefix        = "${var.name}-rds-mon-"
  assume_role_policy = data.aws_iam_policy_document.rds_monitoring_trust.json
  tags               = var.tags
}

resource "aws_iam_role_policy_attachment" "rds_monitoring" {
  role       = aws_iam_role.rds_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

resource "aws_db_instance" "this" {
  #checkov:skip=CKV_AWS_157:Multi-AZ is set per environment (db_multi_az): true in prod, false in dev to save cost.
  #checkov:skip=CKV_AWS_293:Deletion protection is set per environment: true in prod, false in dev so it can be torn down.
  #checkov:skip=CKV_AWS_161:The app authenticates with the RDS-managed password from Secrets Manager; IAM auth tokens expire every 15 minutes and Prisma cannot refresh them.
  identifier = var.name

  engine         = "postgres"
  engine_version = var.postgres_version
  instance_class = var.db_instance_class

  db_name  = "conduit"
  username = "conduit_admin"
  # RDS generates and rotates the password in Secrets Manager.
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.data.arn

  allocated_storage     = 20
  max_allocated_storage = var.db_max_storage_gb
  storage_type          = "gp3"
  storage_encrypted     = true
  kms_key_id            = aws_kms_key.data.arn

  multi_az               = var.db_multi_az
  db_subnet_group_name   = var.db_subnet_group_name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  parameter_group_name   = aws_db_parameter_group.this.name

  # Automated backups give point-in-time restore within the retention window,
  # independent of the daily AWS Backup recovery points.
  backup_retention_period = var.db_backup_retention_days
  backup_window           = "03:00-03:30"
  maintenance_window      = "sun:04:00-sun:05:00"
  copy_tags_to_snapshot   = true

  deletion_protection       = var.deletion_protection
  skip_final_snapshot       = !var.deletion_protection
  final_snapshot_identifier = var.deletion_protection ? "${var.name}-final" : null

  auto_minor_version_upgrade = true
  apply_immediately          = !var.deletion_protection

  performance_insights_enabled          = true
  performance_insights_retention_period = 7
  performance_insights_kms_key_id       = aws_kms_key.data.arn
  monitoring_interval                   = 60
  monitoring_role_arn                   = aws_iam_role.rds_monitoring.arn
  enabled_cloudwatch_logs_exports       = ["postgresql", "upgrade"]

  tags = merge(var.tags, var.backup_tags)
}

# --- Valkey (Redis-compatible) cache ------------------------------------------

resource "aws_security_group" "cache" {
  name_prefix = "${var.name}-cache-"
  description = "Valkey from EKS nodes"
  vpc_id      = var.vpc_id
  tags        = var.tags

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_vpc_security_group_ingress_rule" "cache" {
  for_each = var.allowed_security_groups

  security_group_id            = aws_security_group.cache.id
  referenced_security_group_id = each.value
  ip_protocol                  = "tcp"
  from_port                    = 6379
  to_port                      = 6379
  description                  = "Valkey from ${each.key}"
}

resource "aws_elasticache_subnet_group" "this" {
  name       = "${var.name}-cache"
  subnet_ids = var.database_subnet_ids
  tags       = var.tags
}

resource "random_password" "cache_auth" {
  length  = 48
  special = false
}

resource "aws_cloudwatch_log_group" "cache_slowlog" {
  name              = "/aws/elasticache/${var.name}/slow-log"
  retention_in_days = var.log_retention_days
  tags              = var.tags
}

# Own parameter group rather than default.valkey8, which cannot be changed.
# Every key is a cache entry with a TTL, so under memory pressure any key may
# be evicted (the default, volatile-lru, would refuse writes if keys without a
# TTL ever filled memory).
resource "aws_elasticache_parameter_group" "cache" {
  name        = "${var.name}-valkey8"
  family      = "valkey8"
  description = "Conduit Valkey 8 cache"

  parameter {
    name  = "maxmemory-policy"
    value = "allkeys-lru"
  }

  tags = var.tags
}

resource "aws_elasticache_replication_group" "this" {
  #checkov:skip=CKV2_AWS_50:Automatic failover is set per environment (cache_num_nodes): on in prod with 2 nodes, off in dev with 1.
  replication_group_id = var.name
  description          = "Conduit read-through cache"

  engine               = "valkey"
  engine_version       = "8.0"
  parameter_group_name = aws_elasticache_parameter_group.cache.name
  node_type            = var.cache_node_type
  port                 = 6379

  # 1 node in dev; 2+ in prod gives a replica in another AZ with automatic
  # failover.
  num_cache_clusters         = var.cache_num_nodes
  automatic_failover_enabled = var.cache_num_nodes > 1
  multi_az_enabled           = var.cache_num_nodes > 1

  subnet_group_name  = aws_elasticache_subnet_group.this.name
  security_group_ids = [aws_security_group.cache.id]

  at_rest_encryption_enabled = true
  kms_key_id                 = aws_kms_key.data.arn
  transit_encryption_enabled = true
  auth_token                 = random_password.cache_auth.result

  # The cache holds only derived data, so it is not backed up: a cold cache
  # after a restore costs latency, not data.
  snapshot_retention_limit = 0

  log_delivery_configuration {
    destination      = aws_cloudwatch_log_group.cache_slowlog.name
    destination_type = "cloudwatch-logs"
    log_format       = "json"
    log_type         = "slow-log"
  }

  apply_immediately = !var.deletion_protection
  tags              = var.tags
}

# --- Application secret ----------------------------------------------------------

resource "random_password" "jwt" {
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret" "app" {
  #checkov:skip=CKV2_AWS_57:Known gap, see docs/known-gaps.md (JWT_SECRET and the Valkey AUTH token). Rotating JWT_SECRET logs every user out, so it needs a two-key rollover first. The database password is rotated by RDS.
  name                    = "${var.secret_prefix}/app"
  description             = "Conduit API runtime configuration (synced to Kubernetes by External Secrets)"
  recovery_window_in_days = var.deletion_protection ? 30 : 0
  kms_key_id              = aws_kms_key.data.arn
  tags                    = var.tags
}

# --- Grafana admin credentials ------------------------------------------------------
#
# Generated here and synced into the monitoring namespace by External Secrets.
# Without it, the Grafana chart generates a random password on every render;
# Argo CD renders without cluster access, so the Secret never matched and
# self-heal kept replacing it (and restarting Grafana).

resource "random_password" "grafana_admin" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "grafana_admin" {
  #checkov:skip=CKV2_AWS_57:Grafana reads the password at start only; rotation needs a restart on change (see docs/known-gaps.md, secret rotation).
  name                    = "${var.secret_prefix}/grafana-admin"
  description             = "Grafana admin login (synced to Kubernetes by External Secrets)"
  recovery_window_in_days = var.deletion_protection ? 30 : 0
  kms_key_id              = aws_kms_key.data.arn
  tags                    = var.tags
}

resource "aws_secretsmanager_secret_version" "grafana_admin" {
  secret_id = aws_secretsmanager_secret.grafana_admin.id
  secret_string = jsonencode({
    username = "admin"
    password = random_password.grafana_admin.result
  })
}

resource "aws_secretsmanager_secret_version" "app" {
  secret_id = aws_secretsmanager_secret.app.id
  secret_string = jsonencode({
    JWT_SECRET = random_password.jwt.result
    REDIS_URL  = "rediss://:${random_password.cache_auth.result}@${aws_elasticache_replication_group.this.primary_endpoint_address}:6379"
    DB_HOST    = aws_db_instance.this.address
    DB_PORT    = tostring(aws_db_instance.this.port)
    DB_NAME    = aws_db_instance.this.db_name
  })
}
