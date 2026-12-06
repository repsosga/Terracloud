
resource "azurerm_policy_definition" "deny_webapp_mi_attach" {
  name         = "deny-webapp-mi-attach"
  policy_type  = "Custom"
  mode         = "All"
  display_name = "Deny attaching the privileged web-app MI to any site but the sanctioned one"

  parameters = jsonencode({
    effect = {
      type          = "String"
      allowedValues = ["Audit", "Deny", "Disabled"]
      defaultValue  = "Audit"
    }
    protectedIdentityId  = { type = "String" }
    sanctionedWebAppName = { type = "String" }
  })

  policy_rule = jsonencode({
    if = {
      allOf = [
        { field = "type", equals = "Microsoft.Web/sites" },
        { field = "Microsoft.Web/sites/identity.userAssignedIdentities", containsKey = "[parameters('protectedIdentityId')]" },
        { field = "name", notEquals = "[parameters('sanctionedWebAppName')]" }
      ]
    }
    then = { effect = "[parameters('effect')]" }
  })
}

data "azurerm_resource_group" "dev" {
  name = "rg-lp-tc-d-gwc-001"
}

data "azurerm_user_assigned_identity" "webapp" {
  name                = "id-lp-tc-d-gwc-001"
  resource_group_name = "rg-lp-tc-d-gwc-001"
}

resource "azurerm_resource_group_policy_assignment" "deny_webapp_mi_attach" {
  name                 = "deny-webapp-mi-attach"
  resource_group_id    = data.azurerm_resource_group.dev.id
  policy_definition_id = azurerm_policy_definition.deny_webapp_mi_attach.id

  parameters = jsonencode({
    effect               = { value = "Audit" }
    protectedIdentityId  = { value = data.azurerm_user_assigned_identity.webapp.id }
    sanctionedWebAppName = { value = var.sanctioned_webapp_name }
  })
}