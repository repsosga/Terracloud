# Temporary: adopts resources created by the apply interrupted by the provider crash
# of 2026-10-31. Remove this file once the import has been applied.

import {
  to = azurerm_service_plan.sp_dev
  id = "${azurerm_resource_group.dev.id}/providers/Microsoft.Web/serverFarms/sp-lp-tc-d-gwc-001"
}

import {
  to = azurerm_private_endpoint.kv_pep
  id = "${azurerm_resource_group.dev.id}/providers/Microsoft.Network/privateEndpoints/pep-lp-tc-d-gwc-kv-001"
}

import {
  to = azurerm_application_insights.monitoring_app_insights
  id = "${azurerm_resource_group.dev.id}/providers/Microsoft.Insights/components/appi-lp-tc-d-gwc-001"
}