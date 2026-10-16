variable "gcp_project_id" {
  description = "GCP project that hosts the preview services."
  type        = string
}

variable "gcp_project_number" {
  description = "Numeric project number; it is part of every Cloud Run URL."
  type        = string

  validation {
    condition     = can(regex("^[0-9]+$", var.gcp_project_number))
    error_message = "gcp_project_number must be digits only."
  }
}

variable "gcp_region" {
  description = "Region for Cloud Run and the registry."
  type        = string
}

variable "github_repository" {
  description = "owner/name of the repository the previews belong to."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$", var.github_repository))
    error_message = "github_repository must look like owner/name."
  }
}

variable "github_repository_id" {
  description = "Numeric repository id (gh api repos/<owner>/<name> --jq .id)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]+$", var.github_repository_id))
    error_message = "github_repository_id must be digits only."
  }
}

variable "github_owner_id" {
  description = "Numeric owner id (gh api repos/<owner>/<name> --jq .owner.id)."
  type        = string

  validation {
    condition     = can(regex("^[0-9]+$", var.github_owner_id))
    error_message = "github_owner_id must be digits only."
  }
}

variable "default_branch" {
  description = "The only branch whose workflows may authenticate."
  type        = string
  default     = "main"

  # Interpolated into a CEL string literal and a branch pattern.
  validation {
    condition     = can(regex("^[A-Za-z0-9._/-]+$", var.default_branch))
    error_message = "default_branch may contain only letters, digits, '.', '_', '/' and '-'."
  }
}

variable "secret_names" {
  description = "Secret Manager containers the preview runtime may read. Values are set by hand and must be fake."
  type        = set(string)
  default     = []

  validation {
    condition     = alltrue([for n in var.secret_names : can(regex("^preview-[a-z0-9-]{1,240}$", n))])
    error_message = "Every secret name must start with preview- and use lowercase letters, digits and dashes."
  }
}

variable "ar_repository" {
  description = "Artifact Registry repository id."
  type        = string
  default     = "preview"
}

variable "registry_cleanup_older_than" {
  description = "Age after which pr- tagged images are deleted, in seconds with an s suffix."
  type        = string
  default     = "1209600s"
}

variable "registry_cleanup_dry_run" {
  description = "Log what the cleanup policies would delete instead of deleting. Turn off after reading the audit log."
  type        = bool
  default     = true
}

variable "run_admin_name_condition" {
  description = "Restrict run.admin to services named *-pr-*. Turn on only after the canary proves the condition works."
  type        = bool
  default     = false
}

variable "enabled" {
  description = "Set the PREVIEW_ENABLED repository variable to true. Leave off until PREVIEW_NEON_API_KEY is set and the default branch's .skeleton/project.json has a preview block, or every pull request close fails its teardown."
  type        = bool
  default     = false
}
