variable "ci_sp_object_id" {
  description = "The object ID of the CI service principal"
  type        = string
}

variable "governance_sp_object_id" {
  description = "Object ID of the service principal of app-lp-tc-ci-governance."
  type        = string
}

variable "plan_sp_object_id" {
  description = "Object ID of the service principal of app-lp-tc-ci-plan (read-only plans on pull requests)."
  type        = string
}
