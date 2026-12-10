# 1. Prefijo de nombres
locals {
  prefijo = "${var.proyecto}-${var.entorno}"
}

# 2. Funciones del sistema: una por responsabilidad
locals {
  funciones = {
    confirmar_venta     = { grupo = "general", tiempo_max = 30, memoria = 256 }
    registrar_venta     = { grupo = "general", tiempo_max = 30, memoria = 256 }
    bloquear_butaca     = { grupo = "general", tiempo_max = 10, memoria = 256 }
    liberar_bloqueos    = { grupo = "general", tiempo_max = 60, memoria = 256 }
    reportes            = { grupo = "general", tiempo_max = 60, memoria = 512 }
    consultar_mapa      = { grupo = "general", tiempo_max = 10, memoria = 256 }
    consultar_cartelera = { grupo = "cartelera", tiempo_max = 10, memoria = 256 }
    notificar           = { grupo = null, tiempo_max = 30, memoria = 128 }
  }

  grupos_seguridad = {
    general   = var.sg_lambdas_id
    cartelera = var.sg_lambda_cartelera_id
  }
}

# 2.1 Variables de entorno: cada función recibe solo las direcciones que usa
locals {
  variables_entorno = {
    confirmar_venta = {
      RDS_PROXY_ENDPOINT = var.rds_proxy_endpoint
      COLA_VENTAS_URL    = var.cola_ventas_url
    }
    registrar_venta = {
      RDS_PROXY_ENDPOINT = var.rds_proxy_endpoint
      COLA_AVISOS_URL    = var.cola_avisos_url
    }
    bloquear_butaca = {
      RDS_PROXY_ENDPOINT = var.rds_proxy_endpoint
    }
    liberar_bloqueos = {
      RDS_PROXY_ENDPOINT = var.rds_proxy_endpoint
    }
    reportes = {
      RDS_PROXY_ENDPOINT = var.rds_proxy_endpoint
    }
    consultar_mapa = {
      RDS_PROXY_ENDPOINT = var.rds_proxy_endpoint
    }
    consultar_cartelera = {
      RDS_PROXY_ENDPOINT_LECTURA = var.rds_proxy_endpoint_lectura
      REDIS_ENDPOINT             = var.redis_endpoint
    }
    notificar = {}
  }
}

# 3. ROLES DE IAM: uno por función, para que cada una tenga solo sus permisos
# 3.1 Rol: solo el servicio de Lambda puede usarlo
resource "aws_iam_role" "funcion" {
  for_each = local.funciones

  name = "${local.prefijo}-${replace(each.key, "_", "-")}"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# 3.2 Permisos básicos: escribir registros y, si va en la VPC, conectarse a ella
resource "aws_iam_role_policy_attachment" "basico" {
  for_each = local.funciones

  role = aws_iam_role.funcion[each.key].name
  policy_arn = (
    each.value.grupo == null
    ? "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
    : "arn:aws:iam::aws:policy/service-role/AWSLambdaVPCAccessExecutionRole"
  )
}

# 3.3 Permisos específicos
locals {
  # El permiso rds-db:connect se escribe con el identificador del proxy (prx-...),
  # que es la última parte de su ARN: arn:aws:rds:region:cuenta:db-proxy:prx-...
  partes_proxy  = split(":", var.rds_proxy_arn)
  conexion_base = "arn:aws:rds-db:${local.partes_proxy[3]}:${local.partes_proxy[4]}:dbuser:${local.partes_proxy[6]}/*"

  usar_base = {
    Effect   = "Allow"
    Action   = "rds-db:connect"
    Resource = local.conexion_base
  }

  permisos = {
    confirmar_venta = [
      local.usar_base,
      { Effect = "Allow", Action = "sqs:SendMessage", Resource = var.cola_ventas_arn },
    ]
    registrar_venta = [
      local.usar_base,
      { Effect = "Allow", Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"], Resource = var.cola_ventas_arn },
      { Effect = "Allow", Action = "sqs:SendMessage", Resource = var.cola_avisos_arn },
    ]
    bloquear_butaca     = [local.usar_base]
    liberar_bloqueos    = [local.usar_base]
    reportes            = [local.usar_base]
    consultar_mapa      = [local.usar_base]
    consultar_cartelera = [local.usar_base]
    notificar = [
      { Effect = "Allow", Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"], Resource = var.cola_avisos_arn },
      { Effect = "Allow", Action = ["ses:SendEmail", "ses:SendRawEmail"], Resource = var.ses_identidad_arn },
    ]
  }
}

resource "aws_iam_role_policy" "especifico" {
  for_each = local.permisos

  name = "${local.prefijo}-${replace(each.key, "_", "-")}-permisos"
  role = aws_iam_role.funcion[each.key].id

  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = each.value
  })
}

# 4. Empaquetado del código de arranque, compartido por todas las funciones
data "archive_file" "codigo_comun" {
  type        = "zip"
  source_dir  = "${path.root}/../lambdas/comun"
  output_path = "${path.root}/.build/comun.zip"
}

# 5. Registros de cada función en CloudWatch, con retención de 30 días
# Mismo horizonte que los respaldos incrementales
# los datos que deben conservarse más tiempo están en los respaldos de Aurora
resource "aws_cloudwatch_log_group" "funcion" {

  #checkov:skip=CKV_AWS_158:Las funciones no registran datos personales y CloudWatch cifra en reposo por defecto
  #checkov:skip=CKV_AWS_338:Ningun RNF exige conservar registros mas de 30 dias; los datos de negocio estan en los respaldos de Aurora

  for_each = local.funciones

  name              = "/aws/lambda/${local.prefijo}-${replace(each.key, "_", "-")}"
  retention_in_days = 30
}

# 6. Funciones Lambda: una por cada elemento de la lista
resource "aws_lambda_function" "funcion" {

  #checkov:skip=CKV_AWS_50:Los tiempos de los RNF-21 a RNF-24 se miden con las metricas Duration de Lambda y Latency de API Gateway
  #checkov:skip=CKV_AWS_115:Reservar concurrencia limitaria el escalado en la preventa (RNF-27 y RNF-28)
  #checkov:skip=CKV_AWS_116:Solo aplica a invocaciones asincronas; las fallas de SQS se reintentan desde su cola y liberar-bloqueos se repite cada minuto
  #checkov:skip=CKV_AWS_173:Las variables no contienen secretos, solo endpoints y URLs de colas
  #checkov:skip=CKV_AWS_272:Pendiente para produccion; hoy la integridad del codigo la controlan OIDC, la revision de PR y la aprobacion del despliegue

  for_each = local.funciones

  function_name    = "${local.prefijo}-${replace(each.key, "_", "-")}"
  role             = aws_iam_role.funcion[each.key].arn
  runtime          = "python3.12"
  handler          = "app.handler"
  filename         = data.archive_file.codigo_comun.output_path
  source_code_hash = data.archive_file.codigo_comun.output_base64sha256
  timeout          = each.value.tiempo_max
  memory_size      = each.value.memoria

  environment {
    variables = merge({
      NOMBRE_FUNCION = each.key },
    local.variables_entorno[each.key])
  }

  # Solo las funciones con grupo de seguridad van dentro de la VPC
  dynamic "vpc_config" {
    for_each = each.value.grupo == null ? [] : [each.value.grupo]
    content {
      subnet_ids         = var.subredes_aplicacion_ids
      security_group_ids = [local.grupos_seguridad[vpc_config.value]]
    }
  }

  # Terraform crea la función con el código de arranque y no vuelve a cambiarlo:
  # las actualizaciones del código las hace Ansible
  lifecycle {
    ignore_changes = [filename, source_code_hash]
  }

  depends_on = [
    aws_cloudwatch_log_group.funcion,
    aws_iam_role_policy_attachment.basico,
  ]
}

# 7. DISPARADORES
# 7.1 Cola de ventas pagadas a registrar venta
resource "aws_lambda_event_source_mapping" "cola_ventas" {
  event_source_arn = var.cola_ventas_arn
  function_name    = aws_lambda_function.funcion["registrar_venta"].arn
  batch_size       = 10

  # La función necesita sus permisos de lectura antes de que se cree el disparador
  depends_on = [aws_iam_role_policy.especifico]
}

# 7.2 Cola de avisos de venta a notificar
resource "aws_lambda_event_source_mapping" "cola_avisos" {
  event_source_arn = var.cola_avisos_arn
  function_name    = aws_lambda_function.funcion["notificar"].arn
  batch_size       = 10

  depends_on = [aws_iam_role_policy.especifico]
}

# 7.3 EventBridge: liberar bloqueos cada minuto
resource "aws_cloudwatch_event_rule" "liberar_bloqueos" {
  name                = "${local.prefijo}-liberar-bloqueos"
  description         = "Activa liberar bloqueos cada minuto para devolver a la venta las butacas sin pago"
  schedule_expression = "rate(1 minute)"
}

resource "aws_cloudwatch_event_target" "liberar_bloqueos" {
  rule = aws_cloudwatch_event_rule.liberar_bloqueos.name
  arn  = aws_lambda_function.funcion["liberar_bloqueos"].arn
}

# EventBridge necesita permiso de la función para poder invocarla
resource "aws_lambda_permission" "eventbridge_liberar_bloqueos" {
  statement_id  = "PermitirEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.funcion["liberar_bloqueos"].function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.liberar_bloqueos.arn
}