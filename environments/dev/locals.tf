locals {
  common_tags = {
    owner               = "platform"
    environment         = "dev"
    workload            = "terracloud"
    data-classification = "internal"
    compliance-dora     = "true"
    compliance-rgpd     = "false"
  }
}

locals {
  name_suffix = "de4d93ee"
}