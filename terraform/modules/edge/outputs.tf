output "api_id" {
  description = "ID de la API, para las alarmas de CloudWatch"
  value       = aws_api_gateway_rest_api.principal.id
}

output "api_url" {
  description = "Dirección directa de la API, para pruebas"
  value       = aws_api_gateway_stage.principal.invoke_url
}

output "cloudfront_dominio" {
  description = "Dirección pública de la web"
  value       = aws_cloudfront_distribution.principal.domain_name
}

output "cloudfront_id" {
  description = "ID de la distribución de CloudFront, para alarmas o invalidaciones de caché"
  value       = aws_cloudfront_distribution.principal.id
}

output "cognito_user_pool_id" {
  description = "ID del grupo de usuarios de Cognito, para la configuración de la web, la app y las cajas"
  value       = aws_cognito_user_pool.principal.id
}

output "cognito_cliente_id" {
  description = "ID del cliente de aplicación de Cognito, para la configuración de la web, la app y las cajas"
  value       = aws_cognito_user_pool_client.web.id
}

output "waf_nombre" {
  description = "Nombre de la lista de control web de WAF, para la alarma de peticiones bloqueadas"
  value       = aws_wafv2_web_acl.cloudfront.name
}

output "api_nombre" {
  description = "Nombre de la API REST, para las alarmas de CloudWatch (las métricas de una API REST usan nombre y etapa)"
  value       = aws_api_gateway_rest_api.principal.name
}

output "api_etapa" {
  description = "Nombre de la etapa de la API, para las alarmas de CloudWatch"
  value       = aws_api_gateway_stage.principal.stage_name
}

output "waf_regional_nombre" {
  description = "Nombre de la lista de control web regional de WAF, para la alarma de peticiones bloqueadas en la API"
  value       = aws_wafv2_web_acl.api.name
}
