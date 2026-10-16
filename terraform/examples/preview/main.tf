terraform {
  required_version = ">= 1.6.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
    github = {
      source  = "integrations/github"
      version = "~> 6.0"
    }
  }
}

provider "google" {
  project = "example-project"
  region  = "europe-west1"
}

provider "github" {
  owner = "example-org"
}

module "preview" {
  source = "../../modules/preview"

  gcp_project_id       = "example-project"
  gcp_project_number   = "123456789012"
  gcp_region           = "europe-west1"
  github_repository    = "example-org/example-repo"
  github_repository_id = "111111111"
  github_owner_id      = "222222222"
  secret_names         = ["preview-session-key"]

  # Turned on last: after PREVIEW_NEON_API_KEY is set in the preview environment and the default
  # branch's .skeleton/project.json carries a preview block. Until then the workflows stay off.
  enabled = false
}

output "wif_provider" {
  value = module.preview.wif_provider
}
