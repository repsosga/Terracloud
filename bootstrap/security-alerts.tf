data "azurerm_resource_group" "security_alerts" {
  name = "rg-lp-tc-d-gwc-sec-001"
}

data "azurerm_monitor_action_group" "security_alerts_guard" {
  name                = "ag-lp-tc-d-gwc-guard-001"
  resource_group_name = data.azurerm_resource_group.security_alerts.name
}

data "azurerm_user_assigned_identity" "security_alerts_webapp" {
  name                = "id-lp-tc-d-gwc-001"
  resource_group_name = data.azurerm_resource_group.dev.name
}

locals {
  security_alerts = {
    "rbac-write" = {
      description    = "A role assignment was created or updated in the subscription (report F11)."
      scope          = data.azurerm_subscription.current.id
      category       = "Administrative"
      operation_name = "Microsoft.Authorization/roleAssignments/write"
      status         = "Succeeded"
    }
    "rbac-delete" = {
      description    = "A role assignment was deleted in the subscription (report F11)."
      scope          = data.azurerm_subscription.current.id
      category       = "Administrative"
      operation_name = "Microsoft.Authorization/roleAssignments/delete"
      status         = "Succeeded"
    }
    "lock-delete" = {
      description    = "A resource lock was deleted in the subscription (report F7)."
      scope          = data.azurerm_subscription.current.id
      category       = "Administrative"
      operation_name = "Microsoft.Authorization/locks/delete"
      status         = "Succeeded"
    }
    "policy-assign-write" = {
      description    = "A policy assignment was created or updated, including a switch to Disabled (report F6)."
      scope          = data.azurerm_subscription.current.id
      category       = "Administrative"
      operation_name = "Microsoft.Authorization/policyAssignments/write"
      status         = "Succeeded"
    }
    "policy-assign-delete" = {
      description    = "A policy assignment was deleted (report F6)."
      scope          = data.azurerm_subscription.current.id
      category       = "Administrative"
      operation_name = "Microsoft.Authorization/policyAssignments/delete"
      status         = "Succeeded"
    }
    "policy-def-write" = {
      description    = "A policy definition was created or updated (report F6)."
      scope          = data.azurerm_subscription.current.id
      category       = "Administrative"
      operation_name = "Microsoft.Authorization/policyDefinitions/write"
      status         = "Succeeded"
    }
    "policy-def-delete" = {
      description    = "A policy definition was deleted (report F6)."
      scope          = data.azurerm_subscription.current.id
      category       = "Administrative"
      operation_name = "Microsoft.Authorization/policyDefinitions/delete"
      status         = "Succeeded"
    }
    "policy-exempt-write" = {
      description    = "A policy exemption was created or updated: a policy no longer applies somewhere (report F6)."
      scope          = data.azurerm_subscription.current.id
      category       = "Administrative"
      operation_name = "Microsoft.Authorization/policyExemptions/write"
      status         = "Succeeded"
    }
    "policy-deny" = {
      description    = "Azure Policy denied a request, for example an attempt to attach id-lp-tc-d-gwc-001 to another web app (report F6)."
      scope          = data.azurerm_subscription.current.id
      category       = "Policy"
      operation_name = "Microsoft.Authorization/policies/deny/action"
      status         = null
    }
    "mi-assign" = {
      description    = "id-lp-tc-d-gwc-001 was attached to a resource. Expected once per recreation of the web app; check the target in parentResourceId (report F6)."
      scope          = data.azurerm_user_assigned_identity.security_alerts_webapp.id
      category       = "Administrative"
      operation_name = "Microsoft.ManagedIdentity/identityChanges/assignUserAssignedIdentity/action"
      status         = "Succeeded"
    }
  }
}

resource "azurerm_monitor_activity_log_alert" "security" {
  for_each = local.security_alerts

  name                = "alert-lp-tc-d-gwc-${each.key}-001"
  resource_group_name = data.azurerm_resource_group.security_alerts.name
  location            = "global"
  scopes              = [each.value.scope]
  description         = each.value.description
  enabled             = true

  tags = data.azurerm_resource_group.security_alerts.tags

  criteria {
    category       = each.value.category
    operation_name = each.value.operation_name
    status         = each.value.status
  }

  action {
    action_group_id = data.azurerm_monitor_action_group.security_alerts_guard.id
  }
}