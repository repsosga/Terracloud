data "azurerm_user_assigned_identity" "webapp" {
  name                = "id-lp-tc-d-gwc-001"
  resource_group_name = "rg-lp-tc-d-gwc-001"
}

resource "azurerm_role_assignment" "ci_attach_webapp_mi" {
  scope                = data.azurerm_user_assigned_identity.webapp.id
  role_definition_name = "Managed Identity Operator"
  principal_id         = var.ci_sp_object_id
  principal_type       = "ServicePrincipal"
}