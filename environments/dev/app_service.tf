resource "azurerm_service_plan" "sp_dev" {
  name                = "sp-lp-tc-d-gwc-001"
  location            = "germanywestcentral"
  resource_group_name = azurerm_resource_group.dev.name
  os_type             = "Linux"
  sku_name            = "P1v3"

  tags = local.common_tags
}

resource "azurerm_linux_web_app" "webapp_dev" {
  name                = "webapp-lp-tc-d-gwc-001de4d93ee"
  resource_group_name = azurerm_resource_group.dev.name
  location            = "germanywestcentral"
  service_plan_id     = azurerm_service_plan.sp_dev.id

  webdeploy_publish_basic_authentication_enabled = false
  ftp_publish_basic_authentication_enabled       = false
  https_only                                     = true

  identity {
    type = "SystemAssigned"
  }

  site_config {
  }

  tags = local.common_tags
}

resource "azurerm_role_assignment" "webapp_dev_acr_pull" {
  scope                = azurerm_container_registry.dev.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_linux_web_app.webapp_dev.identity[0].principal_id
}