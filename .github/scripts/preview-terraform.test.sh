#!/usr/bin/env bash
# Text assertions on terraform/modules/preview, each paired with a mutant: a copy
# of the module with exactly one line broken, which the same check must refuse.
# A check that only ever passes proves nothing. These are static checks on the
# source text; what the cloud does with the condition is not covered here and is
# the canary's job (docs/previews.md).
#
# When a terraform binary is on PATH the suite also runs `fmt -check` and, in a
# scratch copy, `init -backend=false` + `validate`. An init that cannot reach the
# provider registry prints a skip line and never counts as a pass.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MODULE_REL=terraform/modules/preview
EXAMPLE_REL=terraform/examples/preview
PASS=0
FAIL=0
SKIP=0

TMPROOT=$(mktemp -d)
trap 'rm -rf "$TMPROOT"' EXIT

# --- checks: each takes a module directory and returns 0 when it holds ----------

has() { grep -Fq -- "$2" "$1/$3"; }

check_wif_repo_id() { has "$1" 'assertion.repository_id == \"${var.github_repository_id}\"' wif.tf; }
check_wif_owner_id() { has "$1" 'assertion.repository_owner_id == \"${var.github_owner_id}\"' wif.tf; }
check_wif_ref() { has "$1" 'assertion.ref == \"refs/heads/${var.default_branch}\"' wif.tf; }
check_wif_deploy_pair() {
  has "$1" 'assertion.workflow_ref == \"${local.deploy_ref}\" && assertion.event_name == \"workflow_run\")' wif.tf
}
check_wif_lifecycle_pair() {
  has "$1" 'assertion.workflow_ref == \"${local.lifecycle_ref}\" && assertion.event_name in [\"pull_request_target\", \"schedule\", \"workflow_dispatch\"])' wif.tf
}
check_wif_join_and() { has "$1" 'attribute_condition = join(" && ", [' wif.tf; }
check_wif_pair_wrapper() {
  has "$1" '"((assertion.workflow_ref == \"${local.deploy_ref}\"' wif.tf &&
    has "$1" ') || (assertion.workflow_ref == \"${local.lifecycle_ref}\"' wif.tf &&
    has "$1" 'workflow_dispatch\"]))",' wif.tf
}
check_wif_lifecycle_ref_file() {
  has "$1" 'preview-lifecycle.yml@refs/heads/${var.default_branch}' wif.tf
}
check_default_branch_validation() {
  awk '
    /^variable "default_branch"/ { inv = 1 }
    inv && /^}/ { inv = 0 }
    inv && /\^\[A-Za-z0-9\._\/-\]\+\$/ { ok = 1 }
    END { exit !ok }
  ' "$1/variables.tf"
}
check_wif_deploy_ref_file() {
  has "$1" 'preview-deploy.yml@refs/heads/${var.default_branch}' wif.tf
}
check_wif_no_ref_type() { ! grep -Fq 'ref_type' "$1/wif.tf"; }
check_wif_no_sub_subject() { ! grep -Eq '"google.subject" *= *"assertion.sub"' "$1/wif.tf"; }

# No project-level grant of serviceAccountUser or serviceAccountTokenCreator, in
# any file: the deployer may act as the runtime SA, resource-level, and nothing else.
check_no_project_level_impersonation() {
  ! awk '
    /^resource "google_project_iam_(member|binding|policy)"/ { inproj = 1 }
    /^resource / && !/^resource "google_project_iam_/ { inproj = 0 }
    inproj && /roles\/iam\.(serviceAccountUser|serviceAccountTokenCreator)/ { bad = 1 }
    END { exit !bad }
  ' "$1"/*.tf
}
check_deployer_acts_as_runtime_only() {
  awk '
    /^resource "google_service_account_iam_member" "deployer_acts_as_runtime"/ { inres = 1 }
    inres && /service_account_id *= *google_service_account\.runtime\.name/ { ok = 1 }
    END { exit !ok }
  ' "$1/deployer.tf"
}

check_secret_prefix_validation() {
  awk '
    /^variable "secret_names"/ { inv = 1 }
    inv && /^}/ { inv = 0 }
    inv && /validation/ { val = 1 }
    inv && val && /\^preview-/ { ok = 1 }
    END { exit !ok }
  ' "$1/variables.tf"
}
check_secret_access_resource_level() {
  has "$1" 'resource "google_secret_manager_secret_iam_member" "runtime_accessor"' runtime.tf &&
    ! grep -Eq 'project_iam_member.*secretAccessor|roles/secretmanager.secretAccessor' <(awk '/^resource "google_project_iam_/ {p=1} /^resource / && !/^resource "google_project_iam_/ {p=0} p' "$1/runtime.tf")
}

check_registry_cleanup() {
  has "$1" 'cleanup_policies {' registry.tf &&
    has "$1" 'tag_prefixes = ["pr-"]' registry.tf &&
    has "$1" 'tag_state  = "UNTAGGED"' registry.tf &&
    has "$1" 'older_than = "86400s"' registry.tf &&
    has "$1" 'cleanup_policy_dry_run = var.registry_cleanup_dry_run' registry.tf
}
check_registry_dry_run_default_on() {
  awk '
    /^variable "registry_cleanup_dry_run"/ { inv = 1 }
    inv && /default *= *true/ { ok = 1 }
    inv && /^}/ { inv = 0 }
    END { exit !ok }
  ' "$1/variables.tf"
}

check_github_branch_policy() {
  has "$1" 'custom_branch_policies = true' github.tf &&
    has "$1" 'branch_pattern = var.default_branch' github.tf
}
check_neon_key_not_in_state() {
  ! grep -Eq 'github_actions_(environment_)?secret|PREVIEW_NEON_API_KEY *=' "$1"/*.tf &&
    grep -Fq 'gh secret set PREVIEW_NEON_API_KEY --env preview' "$1/github.tf"
}
check_apis_keep_enabled() {
  has "$1" 'disable_on_destroy = false' apis.tf
}
check_seam_variables() {
  local v
  for v in PREVIEW_ENABLED PREVIEW_GCP_PROJECT_ID PREVIEW_GCP_PROJECT_NUMBER PREVIEW_GCP_REGION \
    PREVIEW_WIF_PROVIDER PREVIEW_DEPLOYER_SA PREVIEW_RUNTIME_SA PREVIEW_AR_REPOSITORY; do
    grep -Eq "^ +$v +=" "$1/github.tf" || return 1
  done
}
check_enabled_is_opt_in() {
  has "$1" 'PREVIEW_ENABLED            = var.enabled ? "true" : "false"' github.tf &&
    awk '/^variable "enabled"/ { inv = 1 } inv && /default += false/ { ok = 1 } inv && /^}/ { inv = 0 } END { exit !ok }' "$1/variables.tf"
}
check_provider_pins() {
  grep -Fq 'source  = "integrations/github"' "$1/versions.tf" &&
    [ "$(grep -Ec 'version += "~> [0-9]' "$1/versions.tf")" = 2 ]
}

# --- harness ---------------------------------------------------------------------

ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }

# expect_pass <name> <check> : the real module satisfies the check.
# expect_mutant_fails <name> <check> <file> <sed-expr> : the same check refuses a
# copy of the module edited by the sed expression, and the edit really changed it.
expect_pass() {
  if "$2" "$ROOT/$MODULE_REL"; then ok "$1"; else bad "$1 (real module)"; fi
}
expect_mutant_fails() {
  local name=$1 check=$2 file=$3 expr=$4 dir
  dir=$(mktemp -d "$TMPROOT/mut.XXXXXX")
  cp "$ROOT/$MODULE_REL"/*.tf "$dir/"
  sed -E -i.bak "$expr" "$dir/$file" && rm -f "$dir/$file.bak"
  if ! cmp -s "$ROOT/$MODULE_REL/$file" "$dir/$file"; then :; else
    bad "$name (mutant identical to original: sed edit matched nothing)"
    return
  fi
  if "$check" "$dir"; then bad "$name (mutant was accepted)"; else ok "$name (mutant refused)"; fi
}

run_pair() { # name check file expr
  expect_pass "$1" "$2"
  expect_mutant_fails "$1" "$2" "$3" "$4"
}

run_pair "wif requires the repository id" check_wif_repo_id wif.tf '/assertion.repository_id == /d'
run_pair "wif requires the owner id" check_wif_owner_id wif.tf '/assertion.repository_owner_id == /d'
run_pair "wif requires the default-branch ref" check_wif_ref wif.tf '/assertion.ref == /d'
run_pair "wif pairs deploy workflow with workflow_run only" check_wif_deploy_pair wif.tf \
  's/assertion.event_name == \\"workflow_run\\"/assertion.event_name in [\\"workflow_run\\", \\"schedule\\"]/'
run_pair "wif pairs lifecycle workflow with its three events" check_wif_lifecycle_pair wif.tf \
  's/\\"schedule\\", \\"workflow_dispatch\\"\]/\\"schedule\\", \\"workflow_dispatch\\", \\"workflow_run\\"]/'
run_pair "wif pins the deploy workflow to the default branch" check_wif_deploy_ref_file wif.tf \
  's/preview-deploy.yml@refs\/heads\/\$\{var.default_branch\}/preview-deploy.yml@refs\/heads\/feature/'
run_pair "wif joins its clauses with &&" check_wif_join_and wif.tf \
  's/join\(" && "/join(" || "/'
run_pair "wif wraps the workflow/event pair in parentheses" check_wif_pair_wrapper wif.tf \
  's/"\(\(assertion.workflow_ref/"(assertion.workflow_ref/'
run_pair "wif pins the lifecycle workflow to the default branch" check_wif_lifecycle_ref_file wif.tf \
  's/preview-lifecycle.yml@refs\/heads\/\$\{var.default_branch\}/preview-lifecycle.yml/'
run_pair "default_branch is validated before it reaches the condition" check_default_branch_validation variables.tf \
  's/\^\[A-Za-z0-9\._\/-\]\+\$/.*/'
run_pair "wif has no ref_type clause" check_wif_no_ref_type wif.tf \
  's/(assertion.ref == [^,]*),$/\1 \&\& assertion.ref_type == \\"branch\\"",/'
run_pair "wif subject is not the long assertion.sub" check_wif_no_sub_subject wif.tf \
  's/("google.subject" *= *).*/\1"assertion.sub"/'

run_pair "deployer holds no project-level serviceAccountUser or TokenCreator" check_no_project_level_impersonation deployer.tf \
  's/resource "google_service_account_iam_member" "deployer_acts_as_runtime"/resource "google_project_iam_member" "deployer_acts_as_runtime"/'
run_pair "deployer acts as the runtime SA only" check_deployer_acts_as_runtime_only deployer.tf \
  's/service_account_id = google_service_account.runtime.name/service_account_id = google_service_account.deployer.name/'

run_pair "runtime secret_names validation requires the preview- prefix" check_secret_prefix_validation variables.tf \
  's/\^preview-\[/^[/'
run_pair "secretAccessor is granted per secret, never project-level" check_secret_access_resource_level runtime.tf \
  's/resource "google_secret_manager_secret_iam_member" "runtime_accessor"/resource "google_project_iam_member" "runtime_accessor"/'

run_pair "registry cleans pr- tags and untagged images" check_registry_cleanup registry.tf '/tag_prefixes/d'
run_pair "registry cleanup defaults to dry run" check_registry_dry_run_default_on variables.tf \
  '/variable "registry_cleanup_dry_run"/,/^}/ s/default += true/default     = false/'

run_pair "github environment restricts deployment branches" check_github_branch_policy github.tf \
  's/custom_branch_policies = true/custom_branch_policies = false/'
run_pair "the Neon key is never in Terraform state" check_neon_key_not_in_state github.tf \
  's/^locals \{/resource "github_actions_secret" "neon" {\n  repository = "x"\n}\n\nlocals {/'
run_pair "APIs stay enabled on destroy" check_apis_keep_enabled apis.tf \
  's/disable_on_destroy = false/disable_on_destroy = true/'
run_pair "every seam repository variable is set" check_seam_variables github.tf '/PREVIEW_RUNTIME_SA/d'
run_pair "PREVIEW_ENABLED is opt-in, off by default" check_enabled_is_opt_in github.tf \
  's/var.enabled \? "true" : "false"/"true"/'
run_pair "the enabled variable defaults to off" check_enabled_is_opt_in variables.tf \
  '/variable "enabled"/,/^}/ s/default += false/default     = true/'
run_pair "both providers are pinned with a version constraint" check_provider_pins versions.tf \
  '/source +=.*integrations\/github/{n;d;}'

# `terraform test` with mock providers renders the real attribute_condition and
# compares it to the expected string; it inits and tests the module copy itself, so
# it needs the module directory and the provider registry, and no example root.
tftest_in() { # dir : init + test the module copy in dir; 0 when the test passes
  terraform -chdir="$1" init -input=false -no-color >/dev/null 2>&1 &&
    terraform -chdir="$1" test -no-color >/dev/null 2>&1
}
run_tftest() {
  local dir="$SCRATCH/$MODULE_REL" mut name expr out
  if ! out=$(terraform -chdir="$dir" init -input=false -no-color 2>&1) && is_transport_error <<<"$out"; then
    SKIP=$((SKIP + 1))
    echo "skip terraform init could not reach the provider registry: terraform test and its mutants did not run"
    return
  fi
  if tftest_in "$dir"; then ok "terraform test: the WIF condition renders exactly"; else bad "terraform test: the WIF condition"; fi
  for name in 'join by ||' 'parentheses removed' 'lifecycle ref dropped'; do
    case $name in
      'join by ||') expr='s/join\(" && "/join(" || "/' ;;
      'parentheses removed') expr='s/"\(\(assertion.workflow_ref/"(assertion.workflow_ref/' ;;
      *) expr='s/preview-lifecycle.yml@refs\/heads\/\$\{var.default_branch\}/preview-lifecycle.yml/' ;;
    esac
    mut=$(mktemp -d "$TMPROOT/tft.XXXXXX")
    cp -R "$dir" "$mut/preview"
    rm -rf "$mut/preview/.terraform" "$mut/preview/.terraform.lock.hcl"
    sed -E -i.bak "$expr" "$mut/preview/wif.tf" && rm -f "$mut/preview/wif.tf.bak"
    if cmp -s "$dir/wif.tf" "$mut/preview/wif.tf"; then
      bad "terraform test mutant ($name): sed edit matched nothing"
    elif tftest_in "$mut/preview"; then
      bad "terraform test mutant ($name) was accepted"
    else
      ok "terraform test mutant ($name) refused"
    fi
  done
}

# Only a transport failure may skip the init check: an unsatisfiable pin or a lock
# checksum mismatch prints "Failed to query/install provider" too, and is a defect.
is_transport_error() { grep -Eq 'no such host|dial tcp|TLS handshake|connection refused|i/o timeout|could not connect'; }
if is_transport_error <<<'Error: Failed to query available provider packages: no available releases match the given constraints ~> 6.0, ~> 99.0'; then
  bad "init classifier: an unsatisfiable pin must fail, not skip"
elif is_transport_error <<<'Error: Failed to install provider: the current package for hashicorp/google does not match any of the checksums'; then
  bad "init classifier: a checksum mismatch must fail, not skip"
elif is_transport_error <<<'dial tcp: lookup registry.terraform.io: no such host'; then
  ok "init classifier: only transport errors skip"
else
  bad "init classifier: a transport error must skip"
fi

# --- terraform binary: fmt, and offline init + validate in a scratch copy ---------

if ! command -v terraform >/dev/null 2>&1; then
  SKIP=$((SKIP + 1))
  echo "skip terraform is not on PATH: fmt, init, validate and terraform test did not run"
else
  if terraform fmt -check -recursive "$ROOT/terraform" >/dev/null; then ok "terraform fmt -check"; else bad "terraform fmt -check"; fi

  SCRATCH="$TMPROOT/scratch"
  mkdir -p "$SCRATCH/terraform/modules" "$SCRATCH/terraform/examples"
  cp -R "$ROOT/$MODULE_REL" "$SCRATCH/terraform/modules/"
  rm -rf "$SCRATCH/$MODULE_REL/.terraform" "$SCRATCH/$MODULE_REL/.terraform.lock.hcl"

  # The example root is skeleton-only, absent in a project: only its init and
  # validate depend on it. The module's own terraform test runs either way.
  if [ ! -d "$ROOT/$EXAMPLE_REL" ]; then
    SKIP=$((SKIP + 1))
    echo "skip $EXAMPLE_REL is skeleton-only and absent here: the example root's init and validate did not run"
  else
    cp -R "$ROOT/$EXAMPLE_REL" "$SCRATCH/terraform/examples/"
    rm -rf "$SCRATCH/$EXAMPLE_REL/.terraform"
    if out=$(terraform -chdir="$SCRATCH/$EXAMPLE_REL" init -backend=false -input=false -no-color 2>&1); then
      if terraform -chdir="$SCRATCH/$EXAMPLE_REL" validate -no-color >/dev/null 2>&1; then
        ok "terraform init -backend=false + validate"
      else
        bad "terraform validate"
      fi
    elif is_transport_error <<<"$out"; then
      SKIP=$((SKIP + 1))
      echo "skip terraform init could not reach the provider registry: the example root's validate did not run"
    else
      bad "terraform init"
      echo "$out" | tail -10
    fi
  fi
  run_tftest
fi

echo "preview-terraform: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
