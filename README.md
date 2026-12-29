# ecofolk-infra

Terraform for the EcoFolk GCP environments (BUILD_PLAN §11.1). Public repo: nothing here may hold a
secret, and no pull-request path may obtain cloud credentials (`scripts/check-workflows.sh`).

```text
environments/dev/    root module, project ecofolk-dev; applied keyless from main (.github/workflows/infra-apply.yml)
environments/qa/     root module, the QA/test namespace inside ecofolk-dev (#13): own state prefix `qa`, its own Cloud Run
                     service and database on dev's network and SQL instance; never applied by CI
environments/prod/   root module, project ecofolk-prod: the shared modules at prod sizing (#12); CI only validates it,
                     no workflow may plan or apply it (scripts/check-workflows.sh rule 5)
modules/project/     reusable: enables the §11.1 APIs on one project
modules/artifact_registry/  reusable: region-pinned Docker repo with cleanup policies (#4)
modules/network/     reusable: VPC, subnet, Private Service Access for Cloud SQL private IP (#1)
modules/cloudsql/    reusable: Cloud SQL Postgres 16, private IP only, backups on, IAM auth flag (#18)
modules/sql_database/ reusable: one env's own database (ecofolk_qa) on an existing instance; user name only, no user (#13)
modules/cloudrun_api/ reusable: the API on Cloud Run v2, scale-to-zero, Direct VPC egress (#19)
modules/auth/        reusable: Firebase Auth config, email + password off by default, no IdP secrets (#20, #221)
modules/dev_archive_bucket/ reusable: prod bucket for the encrypted dev backup, 90-day unlocked retention (infra#223)
modules/media_bucket/ reusable: private GCS media bucket, Montréal, abort-multipart lifecycle only (#21)
modules/monitoring/  reusable: alerts on API 5xx rate, DB connection and media write failures; channels by ID only (#24); HTTPS uptime checks on API /health and web root (#5);
                     one dashboard, JSON in dashboards/ecofolk.json (#6)
modules/web_hosting/ reusable: Firebase Hosting site for the web build, <project>-web.web.app (#22)
modules/secrets/     reusable: Secret Manager secret containers (no versions), one replica in Montréal (#32)
modules/sql_off_hours/ dev only: Cloud Scheduler stops dev Cloud SQL at 22:15 CT and starts it at 04:45 CT (#14)
modules/idle_sit_sweep/ reusable: Cloud Scheduler POSTs the API's idle-sit sweep with a Google OIDC token, every 2h (dev: 05–21 CT) (#17)
modules/sync_usgs_water/ reusable: Cloud Scheduler POSTs the API's sync-usgs-water daily at 05:00 CT with the sweep invoker's OIDC token (#98)
modules/api_usage_sweep/ reusable: Cloud Scheduler POSTs the API's usage-row sweep daily at 07:00 CT with the sweep invoker's OIDC token (#244)
modules/sync_health/     reusable: Cloud Scheduler POSTs the API's sync-health at 07:15 and 19:15 CT with the sweep invoker's OIDC token (#156)
modules/billing_killswitch/ dev only: budget topic + function that unlinks ecofolk-dev's billing at 100% (#15)
scripts/             check-region-pin.sh (ef#391), check-workflows.sh (E4), test_secret_scan.sh (#33),
                     restore-from-export.sh (#3, run on-site only), check-trivyignore.sh (#9),
                     check-tf-docs.sh (#11) and tests
.terraform-docs.yml  terraform-docs config for the generated block in each modules/<name>/README.md (#11)
.gitleaks.toml       secret-scan rules (#33); allowlist only via .gitleaksignore
.trivyignore         trivy config baseline (#9): each suppressed check ID with a one-line reason and an issue ref
.github/dependabot.yml weekly Dependabot PRs: terraform per env/module dir, github-actions (#10), and npm for tools/firebase (#187)
CONTRIBUTING.md      the boundary (no credentials, IAM or id-token; claude/* branches) and the copy-in checklist
policy/              conftest rules over the HCL (#7): Cloud Run / Cloud SQL / bucket limits, IAM boundary
```

**No GCP key exists anywhere.** `infra-apply.yml` (push to main only) exchanges the job's GitHub OIDC
token through Workload Identity Federation; GCP trusts it only for this repo's `refs/heads/main` and
the `gcp-dev` Environment. PRs run `fmt`, `validate`, `tf-test`, `dashboard-json`, `tflint`, `region-pin`, `restore-script`, `workflow-guard`,
`secret-scan`, `policy` and `trivy` (`ci.yml`) and `tf-docs` (`docs.yml`), and nothing that can reach GCP.

## Plan and apply: only from `main`, locally

Nothing applies from a PR, a `claude/*` branch or a cloud session, and a real `terraform plan` runs only
from `main`: `infra-plan.yml` plans an open PR's head on request (CONTRIBUTING: *How a change lands*), and
the PR otherwise proves itself with the checks (`terraform test` against mock providers, policy, lint).
Dev is applied from `main` by `infra-apply.yml` after the reviewed PR is merged locally (`merge-reviewed-pr.sh`,
E6); `environments/prod` is never applied by CI, and `ecofolk-prod` stays unlinked from billing until go-live.

## Deploying

Who applies prod Terraform, how and why: [docs/runbook.md §12](docs/runbook.md#12-applying-prod-terraform-ecofolk-infra284).

## Docs

| File | What it is for |
| - | - |
| [CONTRIBUTING.md](CONTRIBUTING.md) | How a change lands, and the rules every change follows (no credentials, no IAM, public repo) |
| [SECURITY.md](SECURITY.md) | How to report a vulnerability privately, and what is in scope |
| [docs/runbook.md](docs/runbook.md) | The production runbook: deploy, rollback, restore, rotate a secret, and the one-off pastes |
| [docs/go-live-checklist.md](docs/go-live-checklist.md) | Every go-live step for qa and prod, in order |
| [docs/dns-and-certs.md](docs/dns-and-certs.md) | Who holds the domain and what happens when the certificate expires |
| [docs/alerting-policy.md](docs/alerting-policy.md) | The rules the alerts in `modules/monitoring` depend on |
| [docs/cost-model.md](docs/cost-model.md) | A month of 20 users after the credit, with its line-by-line data in [`cost-model.csv`](docs/cost-model.csv) |
| [docs/reference-data-cost.md](docs/reference-data-cost.md) | How much reference data the ingest jobs pull in, and what it costs on Cloud SQL |

## QA namespace (#13)

QA is a namespace inside `ecofolk-dev`, not a third project (Andy, 2026-10-09). `environments/qa` is its
own root with state prefix `qa` in the same bucket. It looks up dev's VPC, subnet, Cloud SQL instance and
media bucket, and owns only `ecofolk-api-qa` (Cloud Run), the `ecofolk_qa` database with user name
`ecofolk_qa_app` (the user and its password are made out of band, L-SQL), and the `qa/` prefix in dev's
media bucket. It runs as dev's existing runtime SA: no new IAM or WIF.

- **Every module takes `env`** (`dev`, `qa` or `prod`). It is the `env` label on each resource whose type
  takes labels, and it suffixes names: dev and prod keep their names (each owns a project), and qa's
  end in `-qa` (`_qa` / `_QA` where the name can't take a hyphen). C7's `policy/env.rego` refuses a named
  resource whose name doesn't reference `var.env` or `local.env_suffix`, or a labelled one with no `env`
  label.
- **QA shares dev's SQL instance**, so #14's off-hours stop (22:15–04:45 CT) also stops QA, and #15's
  unlink of `ecofolk-dev` takes QA down too. Both are accepted for a test env and match its ops hours.
- **No project-level isolation.** A bad dev apply can touch QA resources; C7's env rule and the separate
  state are the guard. `environments/qa/tests` asserts that no resource name collides between dev and
  qa, and that the qa root never declares a `google_sql_database_instance`.
- **Dev's names don't move.** `environments/dev/tests/dev_names.tftest.hcl` pins dev's existing names as
  literals (`ecofolk-pg`, `ecofolk-api`, the three buckets, the four secret ids): a rename would be a
  destroy-and-create on the push-to-main apply. Dev's calls all take `env` from one `local.env`.
- `infra-apply.yml` applies `environments/dev` only, so QA is planned and applied locally from `main`.

## Module docs (generated, checked in CI)

Each `modules/<name>/README.md` is hand-written prose followed by a block that `terraform-docs`
generates from the module's `*.tf` (requirements, resources, inputs, outputs), between
`<!-- BEGIN_TF_DOCS -->` and `<!-- END_TF_DOCS -->`. Don't edit inside the markers. After changing a
module's variables, outputs or resources, regenerate and commit:

```bash
bash scripts/check-tf-docs.sh --fix
```

PR CI's `tf-docs` job (`.github/workflows/docs.yml`) runs `scripts/check-tf-docs.sh` and fails if a
module has no README, its README lacks the markers, or the generated block has drifted. A new module
ships a README with the two markers in the same PR. Needs terraform-docs 0.20.x.

## Dev billing kill-switch (#15)

A budget only alerts. `modules/billing_killswitch` (called from `environments/dev` only, never prod) is the
cap: budget `ecofolk-dev-killswitch` publishes to topic `ecofolk-dev-killswitch`, and a function unlinks
billing from `ecofolk-dev` once actual spend reaches 100% of the $25/month budget. It ignores every other
budget's messages and every project not on its allowlist (default `["ecofolk-dev"]`).

- **The budget counts gross cost, with credits excluded.** Otherwise the $300 trial credit nets each
  month to about $0, and the switch could never fire while the credit lasts. The budget is created locally
  (ecofolk#885), with `--credit-types-treatment=exclude-all-credits`.
- **Unlinking `ecofolk-dev` also takes the QA namespace (#13) down.** That's accepted.

Details: [modules/billing_killswitch/README.md](modules/billing_killswitch/README.md).

## Policy (cost and safety guards)

Budget is not a cap, so PR CI refuses the expensive or unsafe config in the HCL itself
(`policy/*.rego`, run by conftest on every tracked `*.tf` in the repo, listed by `scripts/policy-files.sh`;
a tracked `*.tf.json` fails the job, because the HCL parser can't read it):

- Cloud Run: only `google_cloud_run_v2_service` and `google_cloud_run_v2_job`; on services,
  `min_instance_count` 0, `max_instance_count` set and at most 3 (5 under `environments/prod/`), no
  `manual_instance_count`, and `scaling_mode` (if set) is `"AUTOMATIC"`;
- Cloud SQL: `tier` on the allowlist in `policy/data.json`, no `REGIONAL` outside prod, prod has
  `deletion_protection = true`;
- buckets: `public_access_prevention = "enforced"` and `uniform_bucket_level_access = true`;
- no `google_service_account_key` anywhere, and no `*_iam_*` resource outside a `local-only/` path;
- Secret Manager: no `google_secret_manager_secret_version` (a secret's value) and no
  `google_secret_manager_secret_iam_*` outside a `local-only/` path; secrets here are empty containers (#32);
- billing kill-switch: every `project_allowlist` (variable default or module argument) is a literal list
  with no `*-prod` id (#15);
- env (#13, `policy/env.rego`): every named resource's name references `var.env` or `local.env_suffix`,
  and every resource whose type takes labels carries an `env` label (`var.env`, or `dev`, `qa`, `prod`);
- every `module` source is a local path (`./` or `../`) that resolves to a directory with tracked `*.tf`,
  so no remote or unresolvable module hides resources from the rules.

A constrained argument must be a literal: `var.x` can't be checked without a plan, so the rule refuses it.
One exception (#39, `policy/module_vars.rego`): a Cloud SQL `tier` or Cloud Run `max_instance_count`
written as exactly `var.X` in a file directly under `modules/<m>/` is accepted when `variable "X"` has a
literal default that passes the dev limits **and** every `module` block calling `modules/<m>` omits X or
passes a literal that passes under that call site's limits (prod limits under `environments/prod/`).
Everything outside `environments/prod/`, `modules/` included, gets the dev limits. Each rule has a passing and a failing fixture in `policy/tests/`.

## Region pin

Every resource runs in `northamerica-northeast1` (Montréal): `modules/project/variables.tf` validates
the `region` variable, and `scripts/check-region-pin.sh` greps the committed `*.tf`/`*.tfvars` for any
other region token or `global`, in any case (#26: GCS reports `NORTHAMERICA-NORTHEAST1`, and an
upper-case `US-CENTRAL1` is caught like lower case). The app repo's own guard (`packages/scripts/src/lint-region-pin.ts`)
covers application code there.

## Module tests (every module PR adds its own)

A PR can't run a real `plan` (no credentials), so each module proves itself with `terraform test`
against `mock_provider "google"`: no credentials, no GCP calls (#8). The rule:

- **every PR that adds a module adds `modules/<name>/tests/*.tftest.hcl` in the same PR**, and every
  PR that changes a module updates its tests to cover the change;
- the tests use `mock_provider "google" {}` and `command = plan` (or `apply`, which is mocked too),
  and assert the region pin, the cost/safety-relevant arguments, the outputs, and that each
  variable `validation` refuses a bad value (`expect_failures`);
- PR CI's `tf-test` job runs `terraform test` in every `modules/*` directory and **fails a module that
  has no `tests/*.tftest.hcl`**, so a module without tests can't merge green.

`terraform test` needs Terraform 1.7 or later (`mock_provider`).

## Running the checks locally

```bash
terraform fmt -check -recursive
for m in modules/*/; do [ -d "$m/tests" ] && terraform -chdir="$m" init -backend=false -input=false && terraform -chdir="$m" test; done
for e in dev qa; do terraform -chdir=environments/$e init -backend=false -input=false && terraform -chdir=environments/$e validate && terraform -chdir=environments/$e test; done
bash scripts/tests/test_check_region_pin.sh && bash scripts/check-region-pin.sh
bash scripts/tests/test_check_workflows.sh && bash scripts/check-workflows.sh
bash scripts/tests/test_restore_from_export.sh
bash scripts/tests/test_secret_scan.sh && gitleaks git --log-opts="HEAD" --config .gitleaks.toml --redact --exit-code 1 .
for f in $(git ls-files 'modules/*/dashboards/*.json'); do jq empty "$f"; done
conftest verify --policy policy --data policy/data.json
python3 -m unittest discover -s modules/billing_killswitch/tests -p 'test_*.py'
bash scripts/tests/test_policy_files.sh
conftest test --parser hcl2 --combine --policy policy --data policy/data.json $(bash scripts/policy-files.sh)
bash scripts/tests/test_check_trivyignore.sh && bash scripts/check-trivyignore.sh
bash scripts/tests/test_check_tf_docs.sh && bash scripts/check-tf-docs.sh
bash scripts/tests/test_check_load_target.sh   # needs Docker (pinned grafana/k6) and jq
trivy config --checks-bundle-repository mirror.gcr.io/aquasec/trivy-checks@sha256:b591e9190cff4aa4e385b1a25bccfd9ecf178d3c77fd194e1410b7ce7e1df058 \
  --misconfig-scanners terraform --severity HIGH,CRITICAL --exit-code 1 --ignorefile .trivyignore .
```

History and rationale: ecofolk#827, #828, #883; design DESIGN-ecofolk-infra-guardrails-E4.
