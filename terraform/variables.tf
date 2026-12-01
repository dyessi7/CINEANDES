variable "proyecto" {
  description = "Nombre del proyecto, usado en nombres y etiquetas de los recursos"
  type        = string
  default     = "cineandes"
}

variable "entorno" {
  description = "Nombre del entorno: dev o prod"
  type        = string
  default     = "dev"
}

variable "region" {
  description = "Región de AWS donde se despliega la infraestructura"
  type        = string
  default     = "us-east-2"
}

variable "vpc_cidr" {
  description = "Rango de direcciones IP de la VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "zonas" {
  description = "Zonas de disponibilidad donde se reparten los recursos"
  type        = list(string)
  default     = ["us-east-2a", "us-east-2b"]
}
variable "correo_ses" {
  description = "Correo del remitente verificado en SES (se pasa desde GitHub Actions)"
  type        = string
}

variable "correo_alarmas" {
  description = "Correo que recibe los avisos de las alarmas (se pasa desde GitHub Actions)"
  type        = string
  sensitive   = true
}