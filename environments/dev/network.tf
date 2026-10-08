resource "azurerm_virtual_network" "dev_vnet" {
  name                = "vnet-lp-tc-d-gwc-001"
  address_space       = ["10.20.0.0/24"]
  location            = var.region
  resource_group_name = azurerm_resource_group.dev.name
  tags                = local.common_tags
}

resource "azurerm_subnet" "appint_subnet" {
  name                 = "snet-lp-tc-d-gwc-appint-001"
  resource_group_name  = azurerm_resource_group.dev.name
  virtual_network_name = azurerm_virtual_network.dev_vnet.name
  address_prefixes     = ["10.20.0.0/26"]

  delegation {
    name = "app-service-integration"

    service_delegation {
      name = "Microsoft.Web/serverFarms"
      actions = [
        "Microsoft.Network/virtualNetworks/subnets/action"
      ]
    }
  }
}

resource "azurerm_subnet" "pep_subnet" {
  name                              = "snet-lp-tc-d-gwc-pep-001"
  resource_group_name               = azurerm_resource_group.dev.name
  virtual_network_name              = azurerm_virtual_network.dev_vnet.name
  address_prefixes                  = ["10.20.0.64/27"]
  private_endpoint_network_policies = "NetworkSecurityGroupEnabled"
  default_outbound_access_enabled   = false
}