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