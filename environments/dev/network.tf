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

resource "azurerm_network_security_group" "pep_nsg" {
  name                = "nsg-lp-tc-d-gwc-pep-001"
  location            = var.region
  resource_group_name = azurerm_resource_group.dev.name
  tags                = local.common_tags

  security_rule {
    name                       = "Allow-AppInt-To-PEP-HTTPS"
    priority                   = 300
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = azurerm_subnet.appint_subnet.address_prefixes[0]
    destination_address_prefix = azurerm_subnet.pep_subnet.address_prefixes[0]
  }

  security_rule {
    name                       = "Deny-All-Inbound"
    priority                   = 4096
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "pep_nsg_assoc" {
  subnet_id                 = azurerm_subnet.pep_subnet.id
  network_security_group_id = azurerm_network_security_group.pep_nsg.id
}

resource "azurerm_network_security_group" "appint_nsg" {
  name                = "nsg-lp-tc-d-gwc-appint-001"
  location            = var.region
  resource_group_name = azurerm_resource_group.dev.name
  tags                = local.common_tags

  security_rule {
    name                       = "Allow-AppInt-To-PEP-HTTPS"
    priority                   = 300
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = azurerm_subnet.appint_subnet.address_prefixes[0]
    destination_address_prefix = azurerm_subnet.pep_subnet.address_prefixes[0]
  }

  security_rule {
    name                       = "Deny-VNet-Outbound"
    priority                   = 4096
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "*"
    destination_address_prefix = "VirtualNetwork"
  }
}

resource "azurerm_subnet_network_security_group_association" "appint_nsg_assoc" {
  subnet_id                 = azurerm_subnet.appint_subnet.id
  network_security_group_id = azurerm_network_security_group.appint_nsg.id
}