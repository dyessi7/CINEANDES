# 1. Red: VPC, subredes, NAT, tablas de rutas y grupos de seguridad
module "network" {
  source = "./modules/network"

  proyecto = var.proyecto
  entorno  = var.entorno
  vpc_cidr = var.vpc_cidr
  zonas    = var.zonas
}

# 2. Cómputo: las 8 Lambdas, conectadas a la red, a los datos y a la mensajería
module "compute" {
  source = "./modules/compute"

  # 2.1 Base del módulo
  proyecto = var.proyecto
  entorno  = var.entorno

  # 2.2 Desde network: dónde se ejecutan las funciones y con qué grupos de seguridad
  subredes_aplicacion_ids = module.network.subredes_aplicacion_ids
  sg_lambdas_id           = module.network.sg_lambdas_id
  sg_lambda_cartelera_id  = module.network.sg_lambda_cartelera_id

  # 2.3 Desde data: RDS Proxy (lectura y escritura, y solo lectura) y Redis
  rds_proxy_endpoint         = module.data.rds_proxy_endpoint
  rds_proxy_endpoint_lectura = module.data.rds_proxy_endpoint_lectura
  rds_proxy_arn              = module.data.rds_proxy_arn
  redis_endpoint             = module.data.redis_endpoint

  # 2.4 Desde messaging: las dos colas y la identidad de SES
  cola_ventas_arn   = module.messaging.cola_ventas_arn
  cola_ventas_url   = module.messaging.cola_ventas_url
  cola_avisos_arn   = module.messaging.cola_avisos_arn
  cola_avisos_url   = module.messaging.cola_avisos_url
  ses_identidad_arn = module.messaging.ses_identidad_arn
}

# 3. Datos: Aurora MySQL, RDS Proxy y ElastiCache Redis en las subredes de datos
module "data" {
  source = "./modules/data"

  # 3.1 Base del módulo
  proyecto = var.proyecto
  entorno  = var.entorno

  # 3.2 Desde network: subredes de datos y grupos de seguridad de cada componente
  subredes_datos_ids = module.network.subredes_datos_ids
  sg_aurora_id       = module.network.sg_aurora_id
  sg_rds_proxy_id    = module.network.sg_rds_proxy_id
  sg_redis_id        = module.network.sg_redis_id
  zonas              = var.zonas
}

# 4. Mensajería: colas SQS de ventas y avisos, e identidad de SES
module "messaging" {
  source = "./modules/messaging"

  proyecto = var.proyecto
  entorno  = var.entorno

  # Correo remitente
  correo_ses = var.correo_ses
}
module "edge" {
  source = "./modules/edge"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  proyecto             = var.proyecto
  entorno              = var.entorno
  funciones_invoke_arn = module.compute.funciones_invoke_arn
  funciones_nombre     = module.compute.funciones_nombre
}

# 6. Operación: alarmas de CloudWatch, temas SNS y AWS Backup
module "operations" {
  source = "./modules/operations"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  proyecto       = var.proyecto
  entorno        = var.entorno
  correo_alarmas = var.correo_alarmas

  funciones_nombre            = module.compute.funciones_nombre
  aurora_cluster_arn          = module.data.aurora_cluster_arn
  aurora_cluster_id           = module.data.aurora_cluster_id
  cola_ventas_fallidos_nombre = module.messaging.cola_ventas_fallidos_nombre
  api_nombre                  = module.edge.api_nombre
  api_etapa                   = module.edge.api_etapa
  waf_nombre                  = module.edge.waf_nombre
  waf_regional_nombre         = module.edge.waf_regional_nombre
}
