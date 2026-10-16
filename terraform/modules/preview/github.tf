resource "github_repository_environment" "preview" {
  repository  = split("/", var.github_repository)[1]
  environment = "preview"

  deployment_branch_policy {
    protected_branches     = false
    custom_branch_policies = true
  }
}

resource "github_repository_environment_deployment_policy" "default_branch" {
  repository     = github_repository_environment.preview.repository
  environment    = github_repository_environment.preview.environment
  branch_pattern = var.default_branch
}

# The Neon API key is never in Terraform state. A human sets it once:
#   gh secret set PREVIEW_NEON_API_KEY --env preview

locals {
  preview_variables = {
    PREVIEW_ENABLED            = var.enabled ? "true" : "false"
    PREVIEW_GCP_PROJECT_ID     = var.gcp_project_id
    PREVIEW_GCP_PROJECT_NUMBER = var.gcp_project_number
    PREVIEW_GCP_REGION         = var.gcp_region
    PREVIEW_WIF_PROVIDER       = google_iam_workload_identity_pool_provider.github.name
    PREVIEW_DEPLOYER_SA        = google_service_account.deployer.email
    PREVIEW_RUNTIME_SA         = google_service_account.runtime.email
    PREVIEW_AR_REPOSITORY      = google_artifact_registry_repository.preview.repository_id
  }
}

resource "github_actions_variable" "preview" {
  for_each = local.preview_variables

  repository    = split("/", var.github_repository)[1]
  variable_name = each.key
  value         = each.value
}
