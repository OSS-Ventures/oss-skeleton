resource "google_service_account" "runtime" {
  project      = var.gcp_project_id
  account_id   = "preview-runtime"
  display_name = "preview runtime"

  depends_on = [google_project_service.preview]
}

resource "google_project_iam_member" "runtime_log_writer" {
  project = var.gcp_project_id
  role    = "roles/logging.logWriter"
  member  = "serviceAccount:${google_service_account.runtime.email}"
}

resource "google_project_iam_member" "runtime_metric_writer" {
  project = var.gcp_project_id
  role    = "roles/monitoring.metricWriter"
  member  = "serviceAccount:${google_service_account.runtime.email}"
}

# Containers only: values are set by hand and must be fake, interchangeable and
# free of side effects, since every preview service can read every one of them.
resource "google_secret_manager_secret" "preview" {
  for_each = var.secret_names

  project   = var.gcp_project_id
  secret_id = each.value

  replication {
    auto {}
  }

  depends_on = [google_project_service.preview]
}

resource "google_secret_manager_secret_iam_member" "runtime_accessor" {
  for_each = var.secret_names

  project   = var.gcp_project_id
  secret_id = google_secret_manager_secret.preview[each.value].secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = "serviceAccount:${google_service_account.runtime.email}"
}
