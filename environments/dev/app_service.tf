resource "azurerm_service_plan" "sp_dev" {
  name                = "sp-lp-tc-d-gwc-001"
  location            = "germanywestcentral"
  resource_group_name = azurerm_resource_group.dev.name
  os_type             = "Linux"
  sku_name            = "P1v3"

  tags = local.common_tags
}