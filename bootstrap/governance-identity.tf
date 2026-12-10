data "azurerm_subscription" "current" {}

data "azurerm_resource_group" "dev" {
  name = "rg-lp-tc-d-gwc-001"
}

locals {
  governance_state_container_scope = "${data.azurerm_subscription.current.id}/resourceGroups/rg-lp-tc-state-gwc-001/providers/Microsoft.Storage/storageAccounts/lptcstategwc001863c6d/blobServices/default/containers/tfstate-governance"
}

resource "azurerm_role_assignment" "governance_policy_manager" {
  scope                = data.azurerm_subscription.current.id
  role_definition_name = "TerraCloud Terraform Policy Manager"
  principal_id         = var.governance_sp_object_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "governance_dev_reader" {
  scope                = data.azurerm_resource_group.dev.id
  role_definition_name = "Reader"
  principal_id         = var.governance_sp_object_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "governance_state" {
  scope                = local.governance_state_container_scope
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = var.governance_sp_object_id
  principal_type       = "ServicePrincipal"
}

resource "azurerm_role_assignment" "plan_governance_state_reader" {
  scope                = local.governance_state_container_scope
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = var.plan_sp_object_id
  principal_type       = "ServicePrincipal"
}