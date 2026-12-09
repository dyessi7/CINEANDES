# 1. Prefijo de nombres
locals {
  prefijo = "${var.proyecto}-${var.entorno}"
}

data "aws_caller_identity" "actual" {}

# 1.1 Claves KMS, una por region
locals {
  politica_clave = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.actual.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        # CloudWatch necesita la clave para publicar en los temas cifrados
        Effect    = "Allow"
        Principal = { Service = "cloudwatch.amazonaws.com" }
        Action    = ["kms:Decrypt", "kms:GenerateDataKey*"]
        Resource  = "*"
      }
    ]
  })
}

resource "aws_kms_key" "principal" {
  description             = "${local.prefijo}-clave"
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = local.politica_clave
}

resource "aws_kms_key" "us_east_1" {
  provider                = aws.us_east_1
  description             = "${local.prefijo}-clave-waf"
  enable_key_rotation     = true
  deletion_window_in_days = 7
  policy                  = local.politica_clave
}

# 2. SNS
# 2.1 Tema de alarmas
resource "aws_sns_topic" "alarmas" {
  name              = "${local.prefijo}-alarmas"
  kms_master_key_id = aws_kms_key.principal.arn
}

resource "aws_sns_topic_subscription" "correo" {
  topic_arn = aws_sns_topic.alarmas.arn
  protocol  = "email"
  endpoint  = var.correo_alarmas
}

# 2.2 Tema de alarmas en us-east-1, solo para la alarma del WAF de CloudFront
resource "aws_sns_topic" "alarmas_waf" {
  provider          = aws.us_east_1
  name              = "${local.prefijo}-alarmas-waf"
  kms_master_key_id = aws_kms_key.us_east_1.arn
}

resource "aws_sns_topic_subscription" "correo_waf" {
  provider  = aws.us_east_1
  topic_arn = aws_sns_topic.alarmas_waf.arn
  protocol  = "email"
  endpoint  = var.correo_alarmas
}

# 3. Alarmas de las Lambdas
resource "aws_cloudwatch_metric_alarm" "lambda_errores" {
  for_each = var.funciones_nombre

  alarm_name          = "${local.prefijo}-${each.key}-errores"
  comparison_operator = "GreaterThanThreshold"
  threshold           = 1
  evaluation_periods  = 1
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarmas.arn]

  # porcentaje de errores en 5 minutos
  metric_query {
    id          = "porcentaje"
    expression  = "100 * errores / llamadas"
    return_data = true
  }

  metric_query {
    id = "errores"
    metric {
      namespace   = "AWS/Lambda"
      metric_name = "Errors"
      period      = 300
      stat        = "Sum"
      dimensions  = { FunctionName = each.value }
    }
  }

  metric_query {
    id = "llamadas"
    metric {
      namespace   = "AWS/Lambda"
      metric_name = "Invocations"
      period      = 300
      stat        = "Sum"
      dimensions  = { FunctionName = each.value }
    }
  }
}

# 4. Alarmas de la API
# En una API REST, el promedio de 5XXError ya es el porcentaje de errores
resource "aws_cloudwatch_metric_alarm" "api_5xx" {
  alarm_name          = "${local.prefijo}-api-5xx"
  namespace           = "AWS/ApiGateway"
  metric_name         = "5XXError"
  dimensions          = { ApiName = var.api_nombre, Stage = var.api_etapa }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0.01
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarmas.arn]
}

resource "aws_cloudwatch_metric_alarm" "api_4xx" {
  alarm_name          = "${local.prefijo}-api-4xx"
  namespace           = "AWS/ApiGateway"
  metric_name         = "4XXError"
  dimensions          = { ApiName = var.api_nombre, Stage = var.api_etapa }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 20
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarmas.arn]
}

# 5. Alarmas de Aurora
resource "aws_cloudwatch_metric_alarm" "aurora_capacidad" {
  alarm_name          = "${local.prefijo}-aurora-capacidad"
  namespace           = "AWS/RDS"
  metric_name         = "ACUUtilization"
  dimensions          = { DBClusterIdentifier = var.aurora_cluster_id }
  statistic           = "Average"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "GreaterThanThreshold"
  threshold           = 90
  alarm_actions       = [aws_sns_topic.alarmas.arn]
}

resource "aws_cloudwatch_metric_alarm" "aurora_replica" {
  alarm_name          = "${local.prefijo}-aurora-replica-atrasada"
  namespace           = "AWS/RDS"
  metric_name         = "AuroraReplicaLagMaximum"
  dimensions          = { DBClusterIdentifier = var.aurora_cluster_id }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 1000
  alarm_actions       = [aws_sns_topic.alarmas.arn]
}

# 6. Alarma de la cola de ventas fallidas
resource "aws_cloudwatch_metric_alarm" "cola_fallidos" {
  alarm_name          = "${local.prefijo}-ventas-fallidas"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = var.cola_ventas_fallidos_nombre }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarmas.arn]
}

# 7. Alarmas de WAF
# 7.1 WAF de CloudFront (sus metricas estan en us-east-1)
resource "aws_cloudwatch_metric_alarm" "waf_bloqueos" {
  provider = aws.us_east_1

  alarm_name          = "${local.prefijo}-waf-bloqueos"
  namespace           = "AWS/WAFV2"
  metric_name         = "BlockedRequests"
  dimensions          = { WebACL = var.waf_nombre, Rule = "ALL" }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 20
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarmas_waf.arn]
}

# 7.2 WAF regional de la API
resource "aws_cloudwatch_metric_alarm" "waf_regional_bloqueos" {
  alarm_name          = "${local.prefijo}-waf-regional-bloqueos"
  namespace           = "AWS/WAFV2"
  metric_name         = "BlockedRequests"
  dimensions          = { WebACL = var.waf_regional_nombre, Rule = "ALL", Region = "us-east-2" }
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 20
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alarmas.arn]
}

# 8. AWS Backup
# 8.1 Boveda
# force_destroy deja borrar la boveda aunque tenga respaldos.
# Solo es para dev: sin esto el destroy falla.
resource "aws_backup_vault" "principal" {
  name          = "${local.prefijo}-boveda"
  force_destroy = true
  kms_key_arn   = aws_kms_key.principal.arn
}

# 8.2 Plan semanal, se guarda 1 año (RNF-04 y RNF-05)
resource "aws_backup_plan" "aurora" {
  name = "${local.prefijo}-plan-aurora"

  rule {
    rule_name         = "semanal"
    target_vault_name = aws_backup_vault.principal.name
    schedule          = "cron(0 5 ? * SUN *)"

    lifecycle {
      delete_after = 365
    }
  }
}

# 8.3 Rol que usa AWS Backup
resource "aws_iam_role" "backup" {
  name = "${local.prefijo}-backup"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "backup.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "backup" {
  role       = aws_iam_role.backup.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSBackupServiceRolePolicyForBackup"
}

# 8.4 Seleccion: que respalda el plan
resource "aws_backup_selection" "aurora" {
  name         = "${local.prefijo}-aurora"
  plan_id      = aws_backup_plan.aurora.id
  iam_role_arn = aws_iam_role.backup.arn
  resources    = [var.aurora_cluster_arn]
}