provider "azurerm" {
  features {}
}

resource "azurerm_resource_group" "dev" {
  name     = "rg-lp-tc-d-weu-001"
  location = "westeurope"

  tags = {
    environment         = "dev"
    workload            = "terracloud"
    data-classification = "internal"
    compliance-dora     = "true"
    compliance-rgpd     = "false"
    owner               = "platform"
  }
}