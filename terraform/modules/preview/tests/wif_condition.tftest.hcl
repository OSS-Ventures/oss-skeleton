# Offline: mock providers, plan only. Asserts the rendered WIF attribute_condition
# string, so the boolean structure is pinned and not just each clause's text.
mock_provider "google" {}
mock_provider "github" {}

variables {
  gcp_project_id       = "example-project"
  gcp_project_number   = "123456789012"
  gcp_region           = "europe-west1"
  github_repository    = "example-org/example-repo"
  github_repository_id = "111111111"
  github_owner_id      = "222222222"
  default_branch       = "main"
  secret_names         = ["preview-session-key"]
}

run "wif_condition_is_exact" {
  command = plan

  assert {
    condition = google_iam_workload_identity_pool_provider.github.attribute_condition == join("", [
      "assertion.repository_id == \"111111111\"",
      " && assertion.repository_owner_id == \"222222222\"",
      " && assertion.ref == \"refs/heads/main\"",
      " && ((assertion.workflow_ref == \"example-org/example-repo/.github/workflows/preview-deploy.yml@refs/heads/main\" && assertion.event_name == \"workflow_run\")",
      " || (assertion.workflow_ref == \"example-org/example-repo/.github/workflows/preview-lifecycle.yml@refs/heads/main\" && assertion.event_name in [\"pull_request_target\", \"schedule\", \"workflow_dispatch\"]))",
    ])
    error_message = "the WIF attribute_condition differs from the expected string"
  }
}
