resource "azurerm_private_dns_zone" "kv_dns_zone" {
  name                = "privatelink.vaultcore.azure.net"
  resource_group_name = azurerm_resource_group.dev.name
  tags                = local.common_tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "kv_dns_link" {
  name                  = "link-vnet-lp-tc-d-gwc-001"
  resource_group_name   = azurerm_resource_group.dev.name
  private_dns_zone_name = azurerm_private_dns_zone.kv_dns_zone.name
  virtual_network_id    = azurerm_virtual_network.dev_vnet.id
  registration_enabled  = false
  tags                  = local.common_tags
}

resource "azurerm_private_endpoint" "kv_pep" {
  name                          = "pep-lp-tc-d-gwc-kv-001"
  location                      = var.region
  resource_group_name           = azurerm_resource_group.dev.name
  subnet_id                     = azurerm_subnet.pep_subnet.id
  custom_network_interface_name = "nic-pep-lp-tc-d-gwc-kv-001"
  tags                          = local.common_tags

  private_service_connection {
    name                           = "kv-pep-connection"
    private_connection_resource_id = azurerm_key_vault.kv_dev.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "kv-dns-zone-group"
    private_dns_zone_ids = [azurerm_private_dns_zone.kv_dns_zone.id]
  }
}