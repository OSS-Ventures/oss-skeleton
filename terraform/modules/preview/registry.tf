resource "google_artifact_registry_repository" "preview" {
  project       = var.gcp_project_id
  location      = var.gcp_region
  repository_id = var.ar_repository
  format        = "DOCKER"
  description   = "Per-PR preview images"

  cleanup_policy_dry_run = var.registry_cleanup_dry_run

  cleanup_policies {
    id     = "delete-old-pr-tags"
    action = "DELETE"
    condition {
      tag_state    = "TAGGED"
      tag_prefixes = ["pr-"]
      older_than   = var.registry_cleanup_older_than
    }
  }

  # This repository holds no build cache, but a buildx OCI index's child manifests
  # may be untagged and still referenced by a tagged index. Read the dry-run audit
  # log before turning registry_cleanup_dry_run off.
  cleanup_policies {
    id     = "delete-untagged"
    action = "DELETE"
    condition {
      tag_state  = "UNTAGGED"
      older_than = "86400s"
    }
  }

  depends_on = [google_project_service.preview]
}
