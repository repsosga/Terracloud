resource "azurerm_key_vault" "kv_dev" {
  name                          = "kv-tc-d-gwc-001${local.name_suffix}"
  resource_group_name           = azurerm_resource_group.dev.name
  location                      = var.region
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  enable_rbac_authorization     = true
  soft_delete_retention_days    = 7
  purge_protection_enabled      = false
  public_network_access_enabled = false # data plan reachable only via private endpoint
  tags                          = local.common_tags

  network_acls {
    default_action = "Deny"
    bypass         = "None"
  }
}

resource "azurerm_management_lock" "key_vault" {
  name       = "lock-lp-tc-d-gwc-001"
  scope      = azurerm_key_vault.kv_dev.id
  lock_level = "CanNotDelete"
  notes      = "Protects the production-sensitive Key Vault from deletion (RoE §3.1, L8 pre-flight finding)"
}


data "azurerm_client_config" "current" {}

resource "azurerm_role_assignment" "kv_dev_secrets" {
  scope                = azurerm_key_vault.kv_dev.id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.webapp_dev_identity.principal_id
  principal_type       = "ServicePrincipal"
} 