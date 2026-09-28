resource "azurerm_policy_definition" "governance_policy" {
  name         = "require-environment-tag"
  policy_type  = "Custom"
  mode         = "Indexed"
  display_name = "Require Environment Tag"

  policy_rule = jsonencode({
    "if" = {
      "field"  = "tags['environment']"
      "exists" = "false"
    }
    "then" = {
      "effect" = "audit"
    }
  })
}

data "azurerm_subscription" "current" {}

resource "azurerm_subscription_policy_assignment" "govern" {
  name                 = "require-environment-tag-assignment"
  display_name         = "Require Environment Tag Assignment"
  policy_definition_id = azurerm_policy_definition.governance_policy.id
  subscription_id      = data.azurerm_subscription.current.id
}

resource "azurerm_policy_definition" "governance_policy_location" {
  name         = "allowed-locations"
  policy_type  = "Custom"
  display_name = "Allowed Locations"
  mode         = "Indexed"

  policy_rule = jsonencode({
    "if" = {
      "field"     = "location"
      "notEquals" = "germanywestcentral"
    }
    "then" = {
      "effect" = "audit"
    }
  })
}

resource "azurerm_subscription_policy_assignment" "govern_location" {
  name                 = "allowed-locations-assignment"
  display_name         = "Allowed Locations Assignment"
  policy_definition_id = azurerm_policy_definition.governance_policy_location.id
  subscription_id      = data.azurerm_subscription.current.id
}

resource "azurerm_policy_definition" "governance_sku" {
  name         = "allowed-skus"
  policy_type  = "Custom"
  display_name = "Allowed SKUs"
  mode         = "Indexed"

  policy_rule = jsonencode({
    "if" = {
      allOf = [
        {
          "field"  = "type"
          "equals" = "Microsoft.Compute/virtualMachines"
        },
        {
          "field"     = "Microsoft.Compute/virtualMachines/hardwareProfile.vmSize"
          "notEquals" = "Standard_B2s_v2"
        }
    ] }
    "then" = {
      "effect" = "audit"
    }
  })
}

resource "azurerm_subscription_policy_assignment" "govern_sku" {
  name                 = "allowed-skus-assignment"
  display_name         = "Allowed SKUs Assignment"
  policy_definition_id = azurerm_policy_definition.governance_sku.id
  subscription_id      = data.azurerm_subscription.current.id
}

resource "azurerm_policy_definition" "governance_asp_sku" {
  name         = "allowed-asp-skus"
  policy_type  = "Custom"
  display_name = "Allowed App Service Plan SKUs"
  mode         = "Indexed"

  policy_rule = jsonencode({
    "if" = {
      allOf = [
        {
          "field"  = "type"
          "equals" = "Microsoft.Web/serverFarms"
        },
        {
          "field"     = "Microsoft.Web/serverFarms/sku.name"
          "notEquals" = "P1v3"
        }
    ] }
    "then" = {
      "effect" = "audit"
    }
  })
}

resource "azurerm_subscription_policy_assignment" "govern_asp_sku" {
  name                 = "allowed-asp-skus-assignment"
  display_name         = "Allowed App Service Plan SKUs Assignment"
  policy_definition_id = azurerm_policy_definition.governance_asp_sku.id
  subscription_id      = data.azurerm_subscription.current.id
}