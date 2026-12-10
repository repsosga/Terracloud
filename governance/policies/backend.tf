terraform {
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.0"
    }
  }
  
  backend "azurerm" {
    resource_group_name  = "rg-lp-tc-state-gwc-001"
    storage_account_name = "lptcstategwc001863c6d"
    container_name       = "tfstate-governance"
    key                  = "environments/policies/terraform.tfstate"
    use_azuread_auth     = true
  }
}