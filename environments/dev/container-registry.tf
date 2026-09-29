resource "azurerm_container_registry" "dev" {
  name                = "lptcdgwc001de4d93ee"
  resource_group_name = azurerm_resource_group.dev.name
  location            = azurerm_resource_group.dev.location
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.common_tags
}