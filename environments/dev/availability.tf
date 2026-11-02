resource "azurerm_application_insights_standard_web_test" "monitor_availability_test" {
  name                    = "avtest-lp-tc-d-gwc-health-001"
  resource_group_name     = azurerm_resource_group.dev.name
  location                = var.region
  application_insights_id = azurerm_application_insights.monitoring_app_insights.id
  frequency               = 300
  timeout                 = 30
  retry_enabled           = true
  enabled                 = true
  tags                    = local.common_tags
  geo_locations           = ["emea-nl-ams-azr", "emea-gb-db3-azr", "emea-fr-pra-edge", "emea-ru-msa-edge", "emea-se-sto-edge"]

  request {
    url = "https://${azurerm_linux_web_app.webapp_dev.default_hostname}/health"
  }

  validation_rules {
    expected_status_code = 200
    ssl_check_enabled    = true
  }
}

resource "azurerm_monitor_metric_alert" "monitor_availability_alert" {
  name                = "alert-lp-tc-d-gwc-health-001"
  resource_group_name = azurerm_resource_group.dev.name
  scopes = [
    azurerm_application_insights_standard_web_test.monitor_availability_test.id,
    azurerm_application_insights.monitoring_app_insights.id,
  ]
  description = "Web App unavailable: /health failed from 3 of 5 test locations"
  severity    = 1
  frequency   = "PT1M"
  window_size = "PT5M"
  tags        = local.common_tags

  application_insights_web_test_location_availability_criteria {
    web_test_id           = azurerm_application_insights_standard_web_test.monitor_availability_test.id
    component_id          = azurerm_application_insights.monitoring_app_insights.id
    failed_location_count = 3
  }

  action {
    action_group_id = azurerm_monitor_action_group.monitoring_action_group.id
  }
}
