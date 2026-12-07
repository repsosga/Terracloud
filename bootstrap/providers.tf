terraform {
  required_version = ">= 1.6"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 3.117"
    }
  }

  backend "azurerm" {
    resource_group_name  = "rg-lp-tc-state-gwc-001"
    storage_account_name = "lptcstategwc001863c6d"
    container_name       = "tfstate"
    key                  = "bootstrap/terraform.tfstate"
    use_azuread_auth     = true
  }
}

provider "azurerm" {
  features {}
  skip_provider_registration = true
}