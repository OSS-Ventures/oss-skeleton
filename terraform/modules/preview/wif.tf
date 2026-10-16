# A pool of its own, so the project's existing repo-scoped pool grants nothing here.
resource "google_iam_workload_identity_pool" "preview" {
  project                   = var.gcp_project_id
  workload_identity_pool_id = "preview-github"
  display_name              = "preview-github"

  depends_on = [google_project_service.preview]
}

locals {
  workflow_ref_prefix = "${var.github_repository}/.github/workflows"
  deploy_ref          = "${local.workflow_ref_prefix}/preview-deploy.yml@refs/heads/${var.default_branch}"
  lifecycle_ref       = "${local.workflow_ref_prefix}/preview-lifecycle.yml@refs/heads/${var.default_branch}"
}

resource "google_iam_workload_identity_pool_provider" "github" {
  project                            = var.gcp_project_id
  workload_identity_pool_id          = google_iam_workload_identity_pool.preview.workload_identity_pool_id
  workload_identity_pool_provider_id = "github"
  display_name                       = "github"

  # The subject is the repository id plus the workflow file name, which stays far
  # under the 127 character limit that assertion.sub can exceed. workflow_ref is
  # owner/repo/.github/workflows/<file>@<ref>, so split("@")[0] then split("/")[4]
  # is the file name. Google documents split() in attribute mappings, but that is
  # still to be proven by the first-apply canary.
  attribute_mapping = {
    "google.subject"                = "assertion.repository_id + \"/\" + assertion.workflow_ref.split(\"@\")[0].split(\"/\")[4]"
    "attribute.repository_id"       = "assertion.repository_id"
    "attribute.repository_owner_id" = "assertion.repository_owner_id"
    "attribute.ref"                 = "assertion.ref"
    "attribute.workflow_ref"        = "assertion.workflow_ref"
    "attribute.event_name"          = "assertion.event_name"
  }

  # Each workflow is paired with the events it may run under: the deploy only
  # after a workflow_run, the lifecycle only on the other three.
  attribute_condition = join(" && ", [
    "assertion.repository_id == \"${var.github_repository_id}\"",
    "assertion.repository_owner_id == \"${var.github_owner_id}\"",
    "assertion.ref == \"refs/heads/${var.default_branch}\"",
    "((assertion.workflow_ref == \"${local.deploy_ref}\" && assertion.event_name == \"workflow_run\") || (assertion.workflow_ref == \"${local.lifecycle_ref}\" && assertion.event_name in [\"pull_request_target\", \"schedule\", \"workflow_dispatch\"]))",
  ])

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }
}

resource "google_service_account_iam_member" "deployer_wif" {
  service_account_id = google_service_account.deployer.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.preview.name}/attribute.repository_id/${var.github_repository_id}"
}
