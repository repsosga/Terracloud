resource "azurerm_log_analytics_workspace" "monitoring" {
  name                          = "log-lp-tc-d-gwc-001"
  location                      = var.region
  resource_group_name           = azurerm_resource_group.dev.name
  sku                           = "PerGB2018"
  retention_in_days             = 30
  tags                          = local.common_tags
  daily_quota_gb                = 3
  local_authentication_disabled = true
}

resource "azurerm_monitor_diagnostic_setting" "monitoring_kv" {
  name                           = "diag-lp-tc-d-gwc-kv-001"
  target_resource_id             = azurerm_key_vault.kv_dev.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.monitoring.id
  log_analytics_destination_type = "Dedicated"

  enabled_log {
    category = "AuditEvent"
  }
}