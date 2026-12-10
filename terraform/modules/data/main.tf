# Obtener información de la cuenta AWS
data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

# Prefijo de nombres y políticas KMS
locals {
  prefijo = "${var.proyecto}-${var.entorno}"

  # Política original: administración mediante IAM.
  # Se mantiene para la clave KMS de Redis.
  politica_kms = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableIAMUserPermissions"
        Effect = "Allow"

        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }

        Action   = "kms:*"
        Resource = "*"
      }
    ]
  })

  # Política específica de Aurora:
  # permite a CloudWatch Logs utilizar la clave KMS
  # únicamente para los grupos de logs de Aurora.
  politica_kms_aurora = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableIAMUserPermissions"
        Effect = "Allow"

        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }

        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowCloudWatchLogsForAurora"
        Effect = "Allow"

        Principal = {
          Service = "logs.${data.aws_region.current.region}.amazonaws.com"
        }

        Action = [
          "kms:Encrypt",
          "kms:Decrypt",
          "kms:ReEncrypt*",
          "kms:GenerateDataKey*",
          "kms:Describe*"
        ]

        Resource = "*"

        Condition = {
          ArnLike = {
            "kms:EncryptionContext:aws:logs:arn" = "arn:aws:logs:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/rds/cluster/${local.prefijo}-aurora/*"
          }
        }
      }
    ]
  })
}

# Grupo de subredes de Aurora
resource "aws_db_subnet_group" "aurora" {
  name        = "${local.prefijo}-aurora"
  description = "Grupo de subredes privadas para Aurora MySQL"
  subnet_ids  = var.subredes_datos_ids

  tags = {
    Name = "${local.prefijo}-aurora"
  }
}

#  AURORA

# Clave KMS administrada para cifrar Aurora

resource "aws_kms_key" "aurora" {
  description             = "Clave KMS para cifrado de Aurora ${local.prefijo}"
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = local.politica_kms_aurora

  tags = {
    Name = "${local.prefijo}-aurora-kms"
  }
}

# Clave KMS administrada para cifrar Redis

resource "aws_kms_key" "redis" {
  description             = "Clave KMS para cifrado de Redis ${local.prefijo}"
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = local.politica_kms

  tags = {
    Name = "${local.prefijo}-redis-kms"
  }
}

# GRUPOS DE LOGS DE AURORA

resource "aws_cloudwatch_log_group" "aurora" {
  #checkov:skip=CKV_AWS_338:No existe un RNF que exija conservar los logs durante un año; se mantiene la retencion de 30 dias definida para el proyecto.

  for_each = toset(["audit", "error", "slowquery"])

  name              = "/aws/rds/cluster/${local.prefijo}-aurora/${each.key}"
  retention_in_days = 30
  kms_key_id        = aws_kms_key.aurora.arn
}

# Clúster Aurora MySQL
resource "aws_rds_cluster" "aurora" {
  #checkov:skip=CKV_AWS_139:La configuracion actual corresponde a DEV y el pipeline destroy necesita permitir la eliminacion de Aurora.
  #checkov:skip=CKV_AWS_326:La recuperacion a puntos de los ultimos 30 dias se cubre mediante los backups automaticos de Aurora; Backtracking no esta contemplado en la arquitectura.
  #checkov:skip=CKV2_AWS_8:El respaldo de Aurora se administra desde el modulo operations mediante AWS Backup, que recibe el ARN del cluster desde el modulo data.

  cluster_identifier = "${local.prefijo}-aurora"

  engine         = "aurora-mysql"
  engine_version = "8.0.mysql_aurora.3.08.0"

  # Exportación de logs de Aurora hacia CloudWatch
  enabled_cloudwatch_logs_exports = [
    "audit",
    "error",
    "slowquery"
  ]

  database_name                = "cineandes"
  master_username              = "admin_cineandes"
  preferred_maintenance_window = "sun:06:00-sun:06:30"
  copy_tags_to_snapshot        = true

  manage_master_user_password = true

  storage_encrypted                   = true
  kms_key_id                          = aws_kms_key.aurora.arn
  backup_retention_period             = 30
  iam_database_authentication_enabled = true

  db_subnet_group_name   = aws_db_subnet_group.aurora.name
  vpc_security_group_ids = [var.sg_aurora_id]

  # Aurora Serverless v2: escala su capacidad según la demanda.
  # Elegido para desarrollo frente a mantener una instancia fija pequeña.
  serverlessv2_scaling_configuration {
    min_capacity = 0.5
    max_capacity = 2
  }

  # Entorno dev: permite destruir la infraestructura desde el pipeline.
  skip_final_snapshot = true
  deletion_protection = false

  # Los grupos de logs deben existir antes de crear Aurora.
  depends_on = [
    aws_cloudwatch_log_group.aurora
  ]
}

# Instancia writer de Aurora en la primera zona
resource "aws_rds_cluster_instance" "writer" {
  #checkov:skip=CKV_AWS_353:Performance Insights no forma parte de la arquitectura ni de los RNF definidos; Aurora se monitorea mediante CloudWatch y Enhanced Monitoring.

  identifier                   = "${local.prefijo}-aurora-writer"
  cluster_identifier           = aws_rds_cluster.aurora.id
  instance_class               = "db.serverless"
  engine                       = aws_rds_cluster.aurora.engine
  engine_version               = aws_rds_cluster.aurora.engine_version
  availability_zone            = var.zonas[0]
  db_subnet_group_name         = aws_db_subnet_group.aurora.name
  publicly_accessible          = false
  auto_minor_version_upgrade   = true
  monitoring_interval          = 60
  monitoring_role_arn          = aws_iam_role.aurora_monitoring.arn
  preferred_maintenance_window = "sun:07:00-sun:07:30"

  tags = {
    Name = "${local.prefijo}-aurora-writer"
  }
}

# Instancia reader de Aurora en la segunda zona
resource "aws_rds_cluster_instance" "reader" {
  #checkov:skip=CKV_AWS_353:Performance Insights no forma parte de la arquitectura ni de los RNF definidos; Aurora se monitorea mediante CloudWatch y Enhanced Monitoring.

  identifier                   = "${local.prefijo}-aurora-reader"
  cluster_identifier           = aws_rds_cluster.aurora.id
  instance_class               = "db.serverless"
  engine                       = aws_rds_cluster.aurora.engine
  engine_version               = aws_rds_cluster.aurora.engine_version
  availability_zone            = var.zonas[1]
  db_subnet_group_name         = aws_db_subnet_group.aurora.name
  publicly_accessible          = false
  auto_minor_version_upgrade   = true
  monitoring_interval          = 60
  monitoring_role_arn          = aws_iam_role.aurora_monitoring.arn
  promotion_tier               = 0
  preferred_maintenance_window = "sun:06:30-sun:07:00"

  depends_on = [aws_rds_cluster_instance.writer]

  tags = {
    Name = "${local.prefijo}-aurora-reader"
  }
}

# ENHANCED MONITORING DE AURORA

# Rol IAM para Enhanced Monitoring

resource "aws_iam_role" "aurora_monitoring" {
  name = "${local.prefijo}-aurora-monitoring-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "monitoring.rds.amazonaws.com"
        }
      }
    ]
  })

  tags = {
    Name = "${local.prefijo}-aurora-monitoring-role"
  }
}

# Asociar política administrada de Enhanced Monitoring

resource "aws_iam_role_policy_attachment" "aurora_monitoring" {
  role       = aws_iam_role.aurora_monitoring.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}

# RDS PROXY

# Rol IAM para RDS Proxy

resource "aws_iam_role" "rds_proxy" {
  name = "${local.prefijo}-rds-proxy-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "rds.amazonaws.com"
        }
      }
    ]
  })
}

# Política IAM para leer el secreto de Aurora

resource "aws_iam_role_policy" "rds_proxy_secrets" {
  name = "${local.prefijo}-rds-proxy-secrets"
  role = aws_iam_role.rds_proxy.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue"
        ]
        Resource = aws_rds_cluster.aurora.master_user_secret[0].secret_arn
      }
    ]
  })
}

# RDS Proxy

resource "aws_db_proxy" "aurora" {
  name                   = "${local.prefijo}-rds-proxy"
  engine_family          = "MYSQL"
  debug_logging          = false
  require_tls            = true
  role_arn               = aws_iam_role.rds_proxy.arn
  vpc_subnet_ids         = var.subredes_datos_ids
  vpc_security_group_ids = [var.sg_rds_proxy_id]

  auth {
    auth_scheme = "SECRETS"
    iam_auth    = "REQUIRED"
    secret_arn  = aws_rds_cluster.aurora.master_user_secret[0].secret_arn
  }

  depends_on = [
    aws_iam_role_policy.rds_proxy_secrets
  ]

  tags = {
    Name = "${local.prefijo}-rds-proxy"
  }
}

# Grupo de destino de RDS Proxy

resource "aws_db_proxy_default_target_group" "aurora" {
  db_proxy_name = aws_db_proxy.aurora.name

  connection_pool_config {
    max_connections_percent      = 100
    max_idle_connections_percent = 50
    connection_borrow_timeout    = 120
  }
}

# Asociar el clúster Aurora como destino de RDS Proxy

resource "aws_db_proxy_target" "aurora" {
  db_proxy_name         = aws_db_proxy.aurora.name
  target_group_name     = aws_db_proxy_default_target_group.aurora.name
  db_cluster_identifier = aws_rds_cluster.aurora.id
}

# Endpoint de lectura de RDS Proxy

resource "aws_db_proxy_endpoint" "aurora_lectura" {
  db_proxy_name          = aws_db_proxy.aurora.name
  db_proxy_endpoint_name = "${local.prefijo}-aurora-lectura"
  vpc_subnet_ids         = var.subredes_datos_ids
  vpc_security_group_ids = [var.sg_rds_proxy_id]
  target_role            = "READ_ONLY"
}


# REDIS

# Grupo de subredes de Redis

resource "aws_elasticache_subnet_group" "redis" {
  name        = "${local.prefijo}-redis"
  description = "Grupo de subredes privadas para Redis"
  subnet_ids  = var.subredes_datos_ids

  tags = {
    Name = "${local.prefijo}-redis"
  }
}

# Clúster de replicación Redis

resource "aws_elasticache_replication_group" "redis" {
  #checkov:skip=CKV_AWS_31:Redis solo acepta conexiones desde consultar-cartelera mediante su grupo de seguridad, permanece en subredes privadas y utiliza cifrado en tránsito.

  replication_group_id = "${local.prefijo}-redis"
  description          = "Clúster Redis para CineAndes"

  engine         = "redis"
  engine_version = "7.1"
  node_type      = "cache.t3.micro"

  num_cache_clusters = 2
  maintenance_window = "sun:07:30-sun:08:00"

  port                 = 6379
  parameter_group_name = "default.redis7"

  subnet_group_name  = aws_elasticache_subnet_group.redis.name
  security_group_ids = [var.sg_redis_id]

  automatic_failover_enabled = true
  multi_az_enabled           = true

  at_rest_encryption_enabled = true
  kms_key_id                 = aws_kms_key.redis.arn
  transit_encryption_enabled = true

  tags = {
    Name = "${local.prefijo}-redis"
  }
}