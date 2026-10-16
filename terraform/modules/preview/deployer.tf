resource "google_service_account" "deployer" {
  project      = var.gcp_project_id
  account_id   = "preview-deployer"
  display_name = "preview deployer"

  depends_on = [google_project_service.preview]
}

# Project-level on purpose: Cloud Run has no resource to scope a create to. The
# optional condition narrows it to preview service names once the canary passes.
resource "google_project_iam_member" "deployer_run_admin" {
  project = var.gcp_project_id
  role    = "roles/run.admin"
  member  = "serviceAccount:${google_service_account.deployer.email}"

  dynamic "condition" {
    for_each = var.run_admin_name_condition ? [1] : []
    content {
      title      = "preview services only"
      expression = "resource.name.extract('/services/{name}').matches('.*-pr-[0-9]+$')"
    }
  }
}

resource "google_project_iam_member" "deployer_run_viewer" {
  project = var.gcp_project_id
  role    = "roles/run.viewer"
  member  = "serviceAccount:${google_service_account.deployer.email}"
}

resource "google_artifact_registry_repository_iam_member" "deployer_writer" {
  project    = var.gcp_project_id
  location   = var.gcp_region
  repository = google_artifact_registry_repository.preview.repository_id
  role       = "roles/artifactregistry.writer"
  member     = "serviceAccount:${google_service_account.deployer.email}"
}

# Resource-level: the deployer may act as the runtime SA and as nothing else.
resource "google_service_account_iam_member" "deployer_acts_as_runtime" {
  service_account_id = google_service_account.runtime.name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.deployer.email}"
}
