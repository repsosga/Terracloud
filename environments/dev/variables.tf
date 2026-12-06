variable "image_tag" {
  description = "The image tag to use, equal to the GitHub SHA of the commit that triggered the build"
  type        = string
}

variable "region" {
  description = "The Azure region to deploy resources to"
  type        = string
  default     = "germanywestcentral"
}

variable "alert_email_address" {
  description = "The email address to send alerts to"
  type        = string
  sensitive   = true
}

variable "ci_sp_object_id" {
  description = "The object ID of the CI service principal"
  type        = string
}

variable "sanctioned_webapp_name" {
  description = "The name of the sanctioned web app"
  type        = string
  default     = "webapp-lp-tc-d-gwc-001de4d93ee"
}