resource "azurerm_service_plan" "sp_dev" {
  name                = "sp-lp-tc-d-gwc-001"
  location            = var.region
  resource_group_name = azurerm_resource_group.dev.name
  os_type             = "Linux"
  sku_name            = "P1v3"

  tags = local.common_tags
}

resource "azurerm_linux_web_app" "webapp_dev" {
  name                      = "webapp-lp-tc-d-gwc-001de4d93ee"
  resource_group_name       = azurerm_resource_group.dev.name
  location                  = var.region
  service_plan_id           = azurerm_service_plan.sp_dev.id
  virtual_network_subnet_id = azurerm_subnet.appint_subnet.id

  webdeploy_publish_basic_authentication_enabled = false
  ftp_publish_basic_authentication_enabled       = false
  https_only                                     = true

  app_settings = {
    APP_DEMO_SECRET                       = "@Microsoft.KeyVault(VaultName=${azurerm_key_vault.kv_dev.name};SecretName=app-demo-secret)"
    APPLICATIONINSIGHTS_CONNECTION_STRING = azurerm_application_insights.monitoring_app_insights.connection_string
    AZURE_CLIENT_ID                       = azurerm_user_assigned_identity.webapp_dev_identity.client_id
  }
  key_vault_reference_identity_id = azurerm_user_assigned_identity.webapp_dev_identity.id

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.webapp_dev_identity.id]
  }
  # Container listens on 8080, App Service's default port: no WEBSITES_PORT needed.

  site_config {
    container_registry_use_managed_identity       = true
    container_registry_managed_identity_client_id = azurerm_user_assigned_identity.webapp_dev_identity.client_id
    ftps_state                                    = "Disabled"
    health_check_path                             = "/health"
    health_check_eviction_time_in_min             = 6
    minimum_tls_version                           = "1.2"
    scm_minimum_tls_version                       = "1.2"
    scm_ip_restriction_default_action             = "Deny"
    scm_use_main_ip_restriction                   = false
    vnet_route_all_enabled                        = true

    application_stack {
      docker_image_name   = "terracloud-api:${var.image_tag}"
      docker_registry_url = "https://${azurerm_container_registry.dev.login_server}"
    }
  }

  tags = local.common_tags

  depends_on = [
    azurerm_role_assignment.webapp_dev_acr_pull,
    azurerm_role_assignment.kv_dev_secrets,
    azurerm_private_endpoint.kv_pep,
    azurerm_private_dns_zone_virtual_network_link.kv_dns_link,
    azurerm_role_assignment.webapp_metrics_publisher
  ]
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

resource "azurerm_role_assignment" "webapp_metrics_publisher" {
  scope                = azurerm_application_insights.monitoring_app_insights.id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_user_assigned_identity.webapp_dev_identity.principal_id
  principal_type       = "ServicePrincipal"
}

data "azuread_service_principal" "ci" {
  display_name = "app-lp-tc-ci"
}

resource "azurerm_role_assignment" "ci_attach_webapp_mi" {
  scope                = azurerm_user_assigned_identity.webapp_dev_identity.id
  role_definition_name = "Managed Identity Operator"
  principal_id         = data.azuread_service_principal.ci.object_id
  principal_type       = "ServicePrincipal"
}