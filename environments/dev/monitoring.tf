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

  metric {
    category = "AllMetrics"
    enabled  = false
  }
}

resource "azurerm_monitor_action_group" "monitoring_action_group" {
  name                = "ag-lp-tc-d-gwc-001"
  resource_group_name = azurerm_resource_group.dev.name
  short_name          = "lptc-sec"
  tags                = local.common_tags

  email_receiver {
    name                    = "platform-team"
    email_address           = var.alert_email_address
    use_common_alert_schema = true
  }
}

resource "azurerm_monitor_activity_log_alert" "monitor_kv_write_alert" {
  name                = "alert-lp-tc-d-gwc-kv-001"
  resource_group_name = azurerm_resource_group.dev.name
  scopes              = [azurerm_key_vault.kv_dev.id]
  description         = "Alert for Key Vault writing activity"
  enabled             = true
  tags                = local.common_tags

  criteria {
    category       = "Administrative"
    operation_name = "Microsoft.KeyVault/vaults/write"
    status         = "Succeeded"
  }

  action {
    action_group_id = azurerm_monitor_action_group.monitoring_action_group.id
  }
}


resource "azurerm_monitor_activity_log_alert" "monitor_logs_write_alert" {
  name                = "alert-lp-tc-d-gwc-diag-001"
  resource_group_name = azurerm_resource_group.dev.name
  scopes              = [azurerm_resource_group.dev.id]
  description         = "Alert for Log Analytics writing activity"
  enabled             = true
  tags                = local.common_tags

  criteria {
    category       = "Administrative"
    operation_name = "Microsoft.Insights/diagnosticSettings/write"
    status         = "Succeeded"
  }

  action {
    action_group_id = azurerm_monitor_action_group.monitoring_action_group.id
  }
}

resource "azurerm_application_insights" "monitoring_app_insights" {
  name                          = "appi-lp-tc-d-gwc-001"
  location                      = var.region
  resource_group_name           = azurerm_resource_group.dev.name
  application_type              = "web"
  local_authentication_disabled = true
  workspace_id                  = azurerm_log_analytics_workspace.monitoring.id
  daily_data_cap_in_gb          = 1
  tags                          = local.common_tags

}