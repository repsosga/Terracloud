resource "azurerm_key_vault" "kv_dev" {
  name                          = "kv-tc-d-gwc-001${local.name_suffix}"
  resource_group_name           = azurerm_resource_group.dev.name
  location                      = var.region
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  enable_rbac_authorization     = true
  soft_delete_retention_days    = 7
  purge_protection_enabled      = false
  public_network_access_enabled = true # Private endpoints will be implemented in a future iteration (roadmap L3)
  tags                          = local.common_tags
}

data "azurerm_client_config" "current" {}

resource "azurerm_role_assignment" "kv_dev_secrets" {
  scope                = azurerm_key_vault.kv_dev.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.webapp_dev_identity.principal_id
  principal_type       = "ServicePrincipal"
} 