locals {
  preview_apis = [
    "run.googleapis.com",
    "artifactregistry.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "sts.googleapis.com",
    "secretmanager.googleapis.com",
  ]
}

resource "google_project_service" "preview" {
  for_each = toset(local.preview_apis)

  project            = var.gcp_project_id
  service            = each.value
  disable_on_destroy = false
}
