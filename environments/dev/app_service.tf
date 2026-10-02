resource "azurerm_service_plan" "sp_dev" {
  name                = "sp-lp-tc-d-gwc-001"
  location            = var.region
  resource_group_name = azurerm_resource_group.dev.name
  os_type             = "Linux"
  sku_name            = "P1v3"

  tags = local.common_tags
}

resource "azurerm_linux_web_app" "webapp_dev" {
  name                = "webapp-lp-tc-d-gwc-001de4d93ee"
  resource_group_name = azurerm_resource_group.dev.name
  location            = var.region
  service_plan_id     = azurerm_service_plan.sp_dev.id

  webdeploy_publish_basic_authentication_enabled = false
  ftp_publish_basic_authentication_enabled       = false
  https_only                                     = true

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.webapp_dev_identity.id]
  }

  site_config {
    container_registry_use_managed_identity       = true
    container_registry_managed_identity_client_id = azurerm_user_assigned_identity.webapp_dev_identity.client_id


    application_stack {
      docker_image_name   = "terracloud-api:${var.image_tag}"
      docker_registry_url = "https://${azurerm_container_registry.dev.login_server}"
    }
  }

  tags       = local.common_tags
  depends_on = [azurerm_role_assignment.webapp_dev_acr_pull]
}

resource "azurerm_role_assignment" "webapp_dev_acr_pull" {
  scope                = azurerm_container_registry.dev.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.webapp_dev_identity.principal_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_user_assigned_identity" "webapp_dev_identity" {
  name                = "id-lp-tc-d-gwc-001"
  resource_group_name = azurerm_resource_group.dev.name
  location            = var.region

  tags = local.common_tags
}