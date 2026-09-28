provider "azurerm" {
  features {}
}

resource "azurerm_resource_group" "dev" {
  name     = "rg-lp-tc-d-gwc-001"
  location = "germanywestcentral"

  tags = {
    environment         = "dev"
    workload            = "terracloud"
    data-classification = "internal"
    compliance-dora     = "true"
    compliance-rgpd     = "false"
    owner               = "platform"
  }
}