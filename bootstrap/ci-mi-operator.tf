resource "azurerm_role_assignment" "ci_attach_webapp_mi" {
  scope                = azurerm_user_assigned_identity.webapp_dev_identity.id
  role_definition_name = "Managed Identity Operator"
  principal_id         = var.ci_sp_object_id
  principal_type       = "ServicePrincipal"
}