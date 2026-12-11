# Go-live checklist: qa, then prod

ecofolk-infra#146. Every `LOCAL FOLLOW-UP` and every `TODO(go-live)` comment on `main`, put in order per
environment, plus the go-live items the issue names that have no comment of their own (billing, DNS,
email-enumeration protection, OAuth providers, TLS to Cloud SQL).

This doc lists steps. It does not do or decide any of them. Anything marked **Andy** is Andy's call and is
left blank here, on purpose.

## How to read it

- **Order.** Do the rows of a table top to bottom. A row that depends on another names it.
- **Source.** `file:line` of the comment on `main`, or the issue. Line numbers drift; re-run the grep below.
- **Who.**
  - **Andy**: the owner. Accounts, billing, decisions, spend, and the 1Password items.
  - **Deployer**: runs `terraform plan`/`apply` from `main` (README: *Plan and apply*) and the ecofolk#408
    deploy.
  - **local coder**: a local session with its own credentials. Writes and runs the out-of-band pastes: IAM,
    DB users, secret versions, settings not in the provider's schema (CONTRIBUTING: *No IAM*).
- **Needs.** An account, a billing link, a 1Password item, or another row. 1Password items are named by
  what they hold; no item name is recorded in this public repo, so the row says which value, not where.
- **Verify.** A read-back you can run. `<project>`, `<bucket>`, `<api-host>` and the like are placeholders; `<region>` is the pinned `northamerica-northeast1`.
  Read-backs print named fields only. Never paste their output into an issue or PR if it carries an
  address.
- **Never** write a secret value, token, account ID, email or IP address into this doc, an issue or a PR.

## The grep

The source list is this, from the repo root on an up-to-date `main` (this doc is excluded, because it
quotes the markers):

```bash
git grep -n -E 'LOCAL FOLLOW-UP|TODO\(go-live\)' -- ':!docs/go-live-checklist.md' | cut -d: -f1,2
```

On `main` at the time of writing it prints **70** lines. Each appears **exactly once** in the
[Source index](#source-index) below, which says where it went: a qa row, a prod row, the dev-only list, or
"reference" (the line mentions a follow-up but is not one).

To check the index still matches the grep (no output means it matches):

```bash
diff \
  <(git grep -n -E 'LOCAL FOLLOW-UP|TODO\(go-live\)' -- ':!docs/go-live-checklist.md' | cut -d: -f1,2) \
  <(sed -n '/^## Source index/,/^## /p' docs/go-live-checklist.md | grep -oE '^\| `[^`]+`' | tr -d '|` ')
```

If it prints anything, a comment was added, removed or moved: update the index and the table row it feeds.

Named follow-up tags and where they land: **L-RUN** (Q1, Q4, Q10, P7, P15, P22), **L-SQL** (Q2, P14),
**L-ALERT** (P9), **L-AUTH** (Q8, P20; tagged `L-AUTH` in `modules/auth`, not `LOCAL FOLLOW-UP`, so the grep
does not print it), **L1(a)** (P8, P13), **L1(b)** (dev only). **L-R2PIN**: no comment on `main` carries it;
media moved from R2 to GCS (ef#926), so there is nothing to pin.

---

## qa

QA is a namespace inside `ecofolk-dev`, not a project (#13). It reuses dev's VPC, Cloud SQL instance, media
bucket, runtime service account and Auth config, so several qa rows are dev-project prerequisites. Dev is
already applied by CI (`infra-apply.yml`); `environments/qa` is applied only from `main` by the Deployer.

| # | Step | Source | Who | Needs | Verify |
| - | - | - | - | - | - |
| Q1 | Dev's API runtime service account (`var.api_service_account_id`) exists with **no roles**, and tf-apply holds `roles/iam.serviceAccountUser` on that one SA only (L-RUN items 1–2). QA runs as this SA. | `environments/dev/main.tf:186` | local coder | Local credentials on `ecofolk-dev` | `gcloud iam service-accounts list --project=ecofolk-dev --format='value(name)'` lists it; `gcloud iam service-accounts get-iam-policy <api-sa> --project=ecofolk-dev --format='value(bindings.role)'` shows `roles/iam.serviceAccountUser` |
| Q2 | Create QA's built-in Postgres user (`db_user_name` output, `ecofolk_qa_app`) on dev's instance, password out of band, and give it ownership of `ecofolk_qa` only (L-SQL). Not IAM. | `environments/qa/main.tf:28`, `modules/sql_database/main.tf:17` | local coder | The `ecofolk_qa` database (Q3's apply creates it); a 1Password item for the QA DB password (Andy) | `gcloud sql users list --instance=ecofolk-pg --project=ecofolk-dev --format='value(name)'` includes `ecofolk_qa_app` |
| Q3 | First plan/apply of `environments/qa` from `main` (state prefix `qa` in dev's state bucket). | `environments/qa/main.tf:21` (comment, not a marker) | Deployer | Q1 | `terraform -chdir=environments/qa output database_name` prints `ecofolk_qa`; `output api_uri` prints a run.app URI |
| Q4 | `roles/storage.objectUser` (NOT objectAdmin; #164) for dev's runtime SA on dev's media bucket only. QA writes under `qa/` in that bucket as the same SA (L-RUN, ecofolk#890). The one-time removal of the earlier objectAdmin grant is runbook §9. | `environments/dev/main.tf:438` | local coder | Q1 | `gcloud storage buckets get-iam-policy gs://ecofolk-dev-media --flatten='bindings[].members' --format='value(bindings.role,bindings.members)' \| grep -F 'serviceAccount:ecofolk-api@<dev-project>.iam.gserviceaccount.com'` prints exactly one line, with role `roles/storage.objectUser`: objectUser present **and** objectAdmin absent |
| Q5 | Dev's secret VALUES: one version per container (ecofolk#936), then `roles/secretmanager.secretAccessor` for the runtime SA on each named secret only (L-RUN, ecofolk#890). QA's service takes no `secret_env` today; these are the project's secrets QA would read. | `environments/dev/main.tf:410`, `environments/dev/main.tf:412` | Andy (values), local coder (versions, grants) | A 1Password item per secret name (`modules/secrets/variables.tf` lists the names) | `gcloud secrets versions list <SECRET_NAME> --project=ecofolk-dev --format='value(name,state)'` shows one `ENABLED`; never `access` a version to check it |
| Q6 | `roles/cloudsql.client` for dev's runtime SA (L-RUN item 3, ef#399), before QA's API connects to dev's instance. | `environments/dev/main.tf:186` (item 3) | local coder | Q1 | `gcloud projects get-iam-policy ecofolk-dev --flatten='bindings[].members' --filter='bindings.role=roles/cloudsql.client' --format='value(bindings.role)'` is non-empty |
| Q7 | Email-enumeration protection on (`emailPrivacyConfig.enableImprovedEmailPrivacy`), set out of band: not in the provider's schema. Project-level, so QA shares dev's. | ecofolk#786; `modules/auth/README.md` (*Set out of band*) | local coder | Local credentials on `ecofolk-dev` | GET `https://identitytoolkit.googleapis.com/admin/v2/projects/ecofolk-dev/config` with a bearer token and print only `.emailPrivacyConfig.enableImprovedEmailPrivacy` (jq): `true` |
| Q8 | OAuth providers (Google, then Apple, Facebook) alongside email/password, applied from `local-only/` or by hand (L-AUTH). Each client secret lives in Secret Manager, never in Terraform. | `modules/auth/main.tf:10`; `modules/auth/README.md` (*Sign-in providers*) | Andy (developer accounts, OAuth clients), local coder (IdP config) | Google OAuth client; Apple and Facebook developer accounts; a 1Password item per client secret | Firebase console, Authentication → Sign-in method lists each provider enabled; `modules/auth` tests still pass (no IdP resource in the repo) |
| Q9 | TLS to Cloud SQL. `modules/cloudsql` sets `ssl_mode = "ENCRYPTED_ONLY"` (infra#87, PR #205), so the instance refuses a plaintext connection. QA shares dev's instance. Order: (1) the env `POSTGRES_SSL=verify`, `POSTGRES_SSL_CA` and `POSTGRES_SSL_SERVERNAME` is applied to every Cloud Run unit that connects (infra#194, PR #198); (2) the app build that verifies TLS on every Postgres pool (ecofolk#1480, PR ecofolk#1487) is running in the API service and in the migrate and check-config job images, and the same two hold for any deployed QA service or job; (3) only then merge #205, which auto-applies dev (not between 22:15 and 04:45 CT, while dev's database is stopped). Applying before (1) and (2) breaks those database connections. Dev: #205 is merged (a2bededc) and applied. | #87, #194, ecofolk#1480; `modules/cloudsql/main.tf` (`ssl_mode`) | local coder (PRs), Deployer (deploy, apply) | infra#194 applied; the ecofolk#1480 build deployed | `gcloud sql instances describe ecofolk-pg --project=ecofolk-dev --format='value(settings.ipConfiguration.sslMode)'` prints `ENCRYPTED_ONLY`; the API's `/health` still returns 200 and a request that reads the database still succeeds |
| Q10 | First real QA deploy (ef#408): `allUsers` → `roles/run.invoker` on `ecofolk-api-qa`, and the deploy sets the service's database, user and media prefix from `environments/qa` outputs (L-RUN). | `environments/qa/main.tf:30` | Deployer (deploy), local coder (invoker binding) | Q2–Q6; the real image | `gcloud run services get-iam-policy ecofolk-api-qa --region=<region> --project=ecofolk-dev --format='value(bindings.role)'` includes `roles/run.invoker`; an unauthenticated `curl -fsS https://<qa-api-host>/health` returns 200 |
| Q11 | QA's migrate SA as a `CLOUD_IAM_SERVICE_ACCOUNT` database user on dev's instance, with rights on `ecofolk_qa` only (L-SQL; the exact steps are in #145's PR). QA environment, not the launch path. | `environments/qa/main.tf:118` | Deployer (at ef#408) | Q1, Q3 | `gcloud sql users list --instance=<dev-instance> --project=ecofolk-dev --format='value(name,type)'` shows the SA with type `CLOUD_IAM_SERVICE_ACCOUNT`; its grants cover `ecofolk_qa` only |

---

## prod

`ecofolk-prod` stays unlinked from billing until go-live, and no workflow plans or applies
`environments/prod` (`ci.yml` only validates it; `scripts/check-workflows.sh` rule 5).

| # | Step | Source | Who | Needs | Verify |
| - | - | - | - | - | - |
| P1 | DNS and registrar: fill `docs/dns-and-certs.md` §4 (domain name, registrar A or B, API path 2.2a or 2.2b). It is blank on purpose. The prod web host (`var.web_host`, no default) follows from it. | `docs/dns-and-certs.md` §4; ecofolk#670; `environments/prod/variables.tf:19` | **Andy** | The registrar account; the domain | §4's table has a Choice, Decided by and Date in every row |
| P2 | Link billing to `ecofolk-prod`. | issue #146; `README.md:50` | **Andy** | The billing account | `gcloud billing projects describe ecofolk-prod --format='value(billingEnabled)'` prints `True` |
| P3 | Name the prod apply route: who runs it, from where, as which identity. No workflow applies prod, and nothing on `main` says who does. | `environments/prod/main.tf:4` (comment, not a marker); `scripts/check-workflows.sh` rule 5 | **Andy** | — | The route is written down (an issue or the runbook) before P11 |
| P4 | Create the prod state bucket out of band (Montréal, private, versioned, like dev's). | `environments/prod/main.tf:24` | local coder | P2 | `gcloud storage buckets describe gs://<bucket> --format='value(location,versioning_enabled)'` prints `NORTHAMERICA-NORTHEAST1` and `True` |
| P5 | Infra PR: uncomment the `backend "gcs"` block (prefix `prod`) in `environments/prod/main.tf`; the bucket is supplied at init, as for dev, never committed. | `environments/prod/main.tf:24` | local coder | P4 | CI `validate` green on the PR; `terraform -chdir=environments/prod init -backend-config="bucket=<bucket>"` succeeds locally |
| P6 | tf-apply gets `roles/compute.networkAdmin` and `roles/servicenetworking.networksAdmin` on `ecofolk-prod` (or a role that includes them) before the first apply. | `modules/network/main.tf:16` | local coder | P2, P3 (which identity) | `gcloud projects get-iam-policy ecofolk-prod --flatten='bindings[].members' --filter='bindings.role:networkAdmin OR bindings.role:networksAdmin' --format='value(bindings.role)'` shows both |
| P7 | Create the API runtime SA (`var.api_service_account_id`) in `ecofolk-prod` with **no roles**; grant tf-apply `roles/iam.serviceAccountUser` on that one SA only (L-RUN items 1–2). Without it the first apply 403s on `actAs` (#19). | `environments/prod/main.tf:146`, `modules/cloudrun_api/main.tf:22` | local coder | P2 | As Q1, with `--project=ecofolk-prod` |
| P8 | Create `ops-scheduler` in `ecofolk-prod` with `roles/cloudsql.viewer` on the project; grant tf-apply `roles/iam.serviceAccountUser` on that one SA (L1(a) items 1–2). | `environments/prod/main.tf:75`, `modules/cloudsql/export.tf:19` | local coder | P2 | `gcloud iam service-accounts get-iam-policy <ops-scheduler-sa> --project=ecofolk-prod --format='value(bindings.role)'` shows `roles/iam.serviceAccountUser` |
| P9 | L-ALERT for prod: the email notification channel, made by hand in `ecofolk-prod`; the two log filters from the app's real log fields (plus a structured log event where a failure isn't logged distinctly). All three reach the prod apply as inputs, never as a committed tfvars. | `modules/monitoring/alerts.tf:27` | Andy (channel), local coder (filters) | The alert address (Andy's; never in this repo) | `gcloud beta monitoring channels list --project=ecofolk-prod --format='value(name,type)'` shows one `email` channel; the prod plan shows both log-based metrics with non-empty filters |
| P10 | Confirm the prod Cloud SQL tier (cost review). Not a grep hit: the comment reads `go-live:`, not `TODO(go-live)`. | `environments/prod/main.tf:83` | **Andy** | `docs/cost-model.md` | The comment is resolved in a PR (tier kept or changed) |
| P10a | **Done 2026-12-08** (infra#219 sitting 2; verified in ecofolk#1507). The migrate SA and the sweep invoker SA exist in `ecofolk-prod`, created keyless, no roles. Supplying their emails is P11's input (tfvars file outside the repo), not a separate step. | `environments/prod/main.tf:209`, `environments/prod/main.tf:266`, `environments/prod/variables.tf:27`, `environments/prod/variables.tf:34` | — | — | `gcloud iam service-accounts list --project=ecofolk-prod --format='value(email)'` lists `ecofolk-migrate@…` and `sweep-invoker@…`; `gcloud iam service-accounts keys list --iam-account=<sa> --managed-by=user --project=ecofolk-prod` is empty for each |
| P11 | First prod plan, then apply, from `main`, by P3's route. | issue #12; `README.md` (*Plan and apply*); inputs `var.migrate_service_account_email`, `var.sweep_invoker_service_account_email` (ecofolk#1507, tfvars outside the repo) | Deployer | P1 (`web_host`), P3–P10a | The apply ends clean; `terraform -chdir=environments/prod output sql_connection_name` prints a value |
| P11b | Second attended prod plan (`-out`) and apply, **before the first prod deploy**, with `api_secret_names` set to all three names and with `contact_url` and `nominatim_base_url` set; the plan is refused if a secret is listed without both. Then `roles/run.developer` for `ecofolk-deploy` on the job `ecofolk-check-config` ONLY. | ecofolk-infra#246; `environments/prod/main.tf:244` | Andy (the two values, ecofolk#400), Deployer (apply), local coder (grant) | P14, P18; ecofolk#400's two values | The apply ends clean; `gcloud run jobs get-iam-policy ecofolk-check-config --region=<region> --project=ecofolk-prod --format='value(bindings.role)'` shows `roles/run.developer` |
| P11c | After P11 creates the job, **before row B2 merges** (the deploy owning the invite job's image), and before the first prod deploy: `roles/run.developer` for `ecofolk-deploy` on the job `ecofolk-invite` ONLY, via `gcloud run jobs add-iam-policy-binding ecofolk-invite --region=<region> --project=ecofolk-prod --member=serviceAccount:<ecofolk-deploy-sa> --role=roles/run.developer`. The Deployer writes the paste; ef-qa QAs it. Dev's twin: `environments/dev/main.tf:294`. | `environments/prod/main.tf:242` | **Andy** (Cloud Shell), Deployer (writes the paste) | P11 (creates the job) | `gcloud run jobs get-iam-policy ecofolk-invite --region=<region> --project=ecofolk-prod --format='value(bindings.role,bindings.members)'` shows that one `roles/run.developer` binding for `ecofolk-deploy`; and `gcloud projects get-iam-policy ecofolk-prod --flatten='bindings[].members' --filter='bindings.role=roles/run.developer AND bindings.members:<ecofolk-deploy-sa>' --format='value(bindings.role)'` prints nothing (no project-level grant) |
| P12 | Conditional: if the first apply 403s on Cloud SQL (`cloudsql.instances.*`), it goes to the Architect and the narrowest role is added locally; if it 403s on `identitytoolkit.config.*`, add `roles/identitytoolkit.admin` on the project. Nothing to do if no 403. | `modules/cloudsql/main.tf:21`, `modules/auth/main.tf:16`, `modules/web_hosting/main.tf:18` (Firebase Hosting: `roles/firebase.admin`, or `roles/firebasehosting.admin` for the site alone) | local coder | P11's result | Re-run of the apply ends clean |
| P13 | Grant the prod Cloud SQL instance's own service account (output `instance_service_account_email`) `roles/storage.objectAdmin` on `ecofolk-prod-sql-exports` only (L1(a) item 3), **before** the 05:15 CT export job's first run (runbook §5). | `modules/cloudsql/export.tf:19` (item 3) | local coder | P11 | `gcloud storage buckets get-iam-policy gs://ecofolk-prod-sql-exports --format='value(bindings.role)'` includes `roles/storage.objectAdmin`; check the grant, not the plan |
| P14 | L-SQL for prod: the app's DB user (password into Secret Manager, never Terraform), and the IAM DB user for the runtime SA with `roles/cloudsql.client` and `roles/cloudsql.instanceUser` on the project. | `modules/cloudsql/main.tf:24` | local coder | P7, P11; a 1Password item for the prod DB password (Andy) | `gcloud sql users list --instance=ecofolk-pg --project=ecofolk-prod --format='value(name,type)'` shows both users |
| P15 | `roles/storage.objectUser` (NOT objectAdmin; #164) for the API runtime SA on the prod media bucket only (L-RUN, ecofolk#890). Upload, read, list and delete are all the API does; it needs no object or managed-folder IAM admin. No HMAC key. | `environments/prod/main.tf:387`, `modules/media_bucket/main.tf:19` | local coder | P7, P11 | `gcloud storage buckets get-iam-policy gs://ecofolk-prod-media --flatten='bindings[].members' --format='value(bindings.role,bindings.members)' \| grep -F 'serviceAccount:ecofolk-api@<prod-project>.iam.gserviceaccount.com'` prints exactly one line, with role `roles/storage.objectUser`: objectUser present **and** objectAdmin absent |
| P16 | `roles/artifactregistry.writer` on `ecofolk-images` for the image-push identity, and `roles/artifactregistry.reader` on it for the Cloud Run service agent. | `modules/artifact_registry/main.tf:14` | local coder | P11 | `gcloud artifacts repositories get-iam-policy ecofolk-images --location=<region> --project=ecofolk-prod --format='value(bindings.role)'` shows both roles |
| P17 | **Done.** `environments/prod` calls `modules/secrets`, `modules/web_hosting`, `modules/migrate_job`, `modules/idle_sit_sweep` and `modules/sync_usgs_water` (ecofolk-infra#143), and `modules/check_config_job` (ecofolk-infra#246). P11 creates the secret containers. "Not in the prod root (P17)" below predates this. | ecofolk-infra#143, #246 | — | — | `terraform -chdir=environments/prod test` passes |
| P18 | Prod secret VALUES (ecofolk#936), before P11b: one version per container (`POSTGRES_PASSWORD`, `POSTGRES_INGEST_PASSWORD`, `NOAA_CDO_TOKEN`), then `roles/secretmanager.secretAccessor` for the runtime SA on each named secret only (L-RUN, ecofolk#890), and for the migrate SA on `POSTGRES_INGEST_PASSWORD`. P11 maps no secret on the API (`api_secret_names` defaults to `[]`), so P11 does not wait on this. | `modules/secrets/main.tf:16`, `modules/secrets/main.tf:18` | Andy (values), local coder (versions, grants) | P11 (creates the containers); a 1Password item per secret name | As Q5, with `--project=ecofolk-prod` |
| P19 | Email-enumeration protection on in `ecofolk-prod`, right after the first `modules/auth` apply. | ecofolk#786 | local coder | P11 | As Q7, for `ecofolk-prod` |
| P20 | OAuth providers in `ecofolk-prod` (L-AUTH), as Q8. | `modules/auth/main.tf:10` | Andy (accounts, OAuth clients), local coder (IdP config) | Q8's accounts; prod redirect URIs from P1's domain | As Q8, in the prod project |
| P21 | TLS to Cloud SQL on the prod instance. Q9's module change covers prod too: before the prod apply that carries it, the prod API and its jobs must run the ecofolk#1480 build with the infra#194 env (`environments/prod` sets it). | #87, #194, ecofolk#1480 | Deployer | Q9 | As Q9, with `--project=ecofolk-prod` |
| P22 | First real prod deploy (ef#408): `allUsers` → `roles/run.invoker` on the prod API service, and `roles/cloudsql.client` for the runtime SA (ef#399) (L-RUN "later" items). | `environments/prod/main.tf:146` (later items) | Deployer (deploy), local coder (bindings) | P11–P21 | As Q10, for the prod service; unauthenticated `curl -fsS https://<api-host>/health` returns 200; the uptime checks go green |
| P23 | The outbound-API safety block must land before ecofolk#400 enables any Cloud Scheduler job: ecofolk#1345, #1346, #1347, #1348 and #1349. Not a grep hit: it comes from the triage, not a code comment. | homeass#4849 Architect triage, https://github.com/rosebud785/homeass/issues/4849#issuecomment-6808429939 | Deployer (checks they are merged) | The five ecofolk issues merged | Each of the five issues is closed or its PR is merged to `main` before the first Scheduler job is enabled |
| P24 | At prod go-live, record a smoke test from prod for every EcoFolk integration before its Scheduler job is enabled (`docs/standards/EXTERNAL_API_SAFE_USE.md` condition 5 in the homeass repo, first scheduling from a new host). Keep it to a handful of requests per provider and watch the response. | homeass#4849 Architect triage, https://github.com/rosebud785/homeass/issues/4849#issuecomment-6808429939 | Deployer | P22; P23 | Per integration, a comment on ecofolk#400 (or its go-live issue) linking the observed run; the Scheduler job is enabled only after it |

---

## Dev only (not a qa or prod step)

**Measured 2026-12-11:** the `source = "../../modules/…"` lines of `environments/dev/main.tf` compared with
`environments/prod/main.tf`:

```bash
diff <(grep -ho 'modules/[a-z_]*"' environments/dev/main.tf | sort -u) \
     <(grep -ho 'modules/[a-z_]*"' environments/prod/main.tf | sort -u)
```

Dev calls two modules prod does not: `billing_killswitch` and `sql_off_hours`. Both still refuse a `*-prod`
project (`modules/sql_off_hours/main.tf:13`; `policy/billing_killswitch.rego` refuses a `*-prod` id on the
allowlist). Every other module dev calls, prod calls too (P17). If this list changes, re-run the diff.

| Hit | What | Why not qa/prod |
| - | - | - |
| `environments/dev/main.tf:102`, `modules/sql_off_hours/main.tf:25`, `modules/sql_off_hours/README.md:23` | `ops-scheduler` gets `roles/cloudsql.editor` on `ecofolk-dev` for the off-hours stop | Dev only, never prod (#14) |
| `environments/dev/main.tf:470`, `modules/billing_killswitch/main.tf:20`, `:22`, `:24`, `modules/billing_killswitch/README.md:55` | Dev budget, kill-switch SA and its grants (L1(b)) | Dev only, never prod (#15) |

### Dev's own calls (the dev twin of a row above)

These hits are in `environments/dev` for a module prod also calls, so the step is real in both; the prod step is the
row named.

| Hit | What | Prod / qa row |
| - | - | - |
| `environments/dev/main.tf:64` | dev twin of P16 |
| `environments/dev/main.tf:82` | dev twin of P8 |
| `environments/dev/main.tf:229` | dev twin of P11b |
| `environments/dev/main.tf:255`, `modules/migrate_job/main.tf:19` | Migrate job SA and grants (ecofolk#1169) | P10a |
| `environments/dev/main.tf:294` | dev twin of P11c |
| `environments/dev/main.tf:320`, `modules/idle_sit_sweep/main.tf:16`, `modules/idle_sit_sweep/README.md:40` | `sweep-invoker` SA, actAs, ef#395 inventory line | P10a |
| `environments/dev/main.tf:341`, `modules/sync_usgs_water/main.tf:15`, `modules/sync_usgs_water/README.md:25` | App side: `/internal/sync-usgs-water` accepts the invoker's email and audience (ecofolk#1092); no IAM here | reference, app side |
| `modules/sync_health/main.tf:20`, `modules/sync_health/README.md:18`, `modules/sync_inaturalist/README.md:25`, `modules/sync_noaa_weather/README.md:25`, `modules/sync_soils/README.md:25` | Same app-side confirmation for the other sync jobs; no IAM here | reference, app side |
| `environments/dev/main.tf:494` | dev twin of P9 |

---

## Source index/,/^## /p' docs/go-live-checklist.md | grep -oE '^\| `[^`]+`' | tr -d '|` ')
```

If it prints anything, a comment was added, removed or moved: update the index and the table row it feeds.

Named follow-up tags and where they land: **L-RUN** (Q1, Q4, Q10, P7, P15, P22), **L-SQL** (Q2, P14),
**L-ALERT** (P9), **L-AUTH** (Q8, P20; tagged `L-AUTH` in `modules/auth`, not `LOCAL FOLLOW-UP`, so the grep
does not print it), **L1(a)** (P8, P13), **L1(b)** (dev only). **L-R2PIN**: no comment on `main` carries it;
media moved from R2 to GCS (ef#926), so there is nothing to pin.

---

## qa

QA is a namespace inside `ecofolk-dev`, not a project (#13). It reuses dev's VPC, Cloud SQL instance, media
bucket, runtime service account and Auth config, so several qa rows are dev-project prerequisites. Dev is
already applied by CI (`infra-apply.yml`); `environments/qa` is applied only from `main` by the Deployer.

| # | Step | Source | Who | Needs | Verify |
| - | - | - | - | - | - |
| Q1 | Dev's API runtime service account (`var.api_service_account_id`) exists with **no roles**, and tf-apply holds `roles/iam.serviceAccountUser` on that one SA only (L-RUN items 1–2). QA runs as this SA. | `environments/dev/main.tf:186` | local coder | Local credentials on `ecofolk-dev` | `gcloud iam service-accounts list --project=ecofolk-dev --format='value(name)'` lists it; `gcloud iam service-accounts get-iam-policy <api-sa> --project=ecofolk-dev --format='value(bindings.role)'` shows `roles/iam.serviceAccountUser` |
| Q2 | Create QA's built-in Postgres user (`db_user_name` output, `ecofolk_qa_app`) on dev's instance, password out of band, and give it ownership of `ecofolk_qa` only (L-SQL). Not IAM. | `environments/qa/main.tf:28`, `modules/sql_database/main.tf:17` | local coder | The `ecofolk_qa` database (Q3's apply creates it); a 1Password item for the QA DB password (Andy) | `gcloud sql users list --instance=ecofolk-pg --project=ecofolk-dev --format='value(name)'` includes `ecofolk_qa_app` |
| Q3 | First plan/apply of `environments/qa` from `main` (state prefix `qa` in dev's state bucket). | `environments/qa/main.tf:21` (comment, not a marker) | Deployer | Q1 | `terraform -chdir=environments/qa output database_name` prints `ecofolk_qa`; `output api_uri` prints a run.app URI |
| Q4 | `roles/storage.objectUser` (NOT objectAdmin; #164) for dev's runtime SA on dev's media bucket only. QA writes under `qa/` in that bucket as the same SA (L-RUN, ecofolk#890). The one-time removal of the earlier objectAdmin grant is runbook §9. | `environments/dev/main.tf:438` | local coder | Q1 | `gcloud storage buckets get-iam-policy gs://ecofolk-dev-media --flatten='bindings[].members' --format='value(bindings.role,bindings.members)' \| grep -F 'serviceAccount:ecofolk-api@<dev-project>.iam.gserviceaccount.com'` prints exactly one line, with role `roles/storage.objectUser`: objectUser present **and** objectAdmin absent |
| Q5 | Dev's secret VALUES: one version per container (ecofolk#936), then `roles/secretmanager.secretAccessor` for the runtime SA on each named secret only (L-RUN, ecofolk#890). QA's service takes no `secret_env` today; these are the project's secrets QA would read. | `environments/dev/main.tf:410`, `environments/dev/main.tf:412` | Andy (values), local coder (versions, grants) | A 1Password item per secret name (`modules/secrets/variables.tf` lists the names) | `gcloud secrets versions list <SECRET_NAME> --project=ecofolk-dev --format='value(name,state)'` shows one `ENABLED`; never `access` a version to check it |
| Q6 | `roles/cloudsql.client` for dev's runtime SA (L-RUN item 3, ef#399), before QA's API connects to dev's instance. | `environments/dev/main.tf:186` (item 3) | local coder | Q1 | `gcloud projects get-iam-policy ecofolk-dev --flatten='bindings[].members' --filter='bindings.role=roles/cloudsql.client' --format='value(bindings.role)'` is non-empty |
| Q7 | Email-enumeration protection on (`emailPrivacyConfig.enableImprovedEmailPrivacy`), set out of band: not in the provider's schema. Project-level, so QA shares dev's. | ecofolk#786; `modules/auth/README.md` (*Set out of band*) | local coder | Local credentials on `ecofolk-dev` | GET `https://identitytoolkit.googleapis.com/admin/v2/projects/ecofolk-dev/config` with a bearer token and print only `.emailPrivacyConfig.enableImprovedEmailPrivacy` (jq): `true` |
| Q8 | OAuth providers (Google, then Apple, Facebook) alongside email/password, applied from `local-only/` or by hand (L-AUTH). Each client secret lives in Secret Manager, never in Terraform. | `modules/auth/main.tf:10`; `modules/auth/README.md` (*Sign-in providers*) | Andy (developer accounts, OAuth clients), local coder (IdP config) | Google OAuth client; Apple and Facebook developer accounts; a 1Password item per client secret | Firebase console, Authentication → Sign-in method lists each provider enabled; `modules/auth` tests still pass (no IdP resource in the repo) |
| Q9 | TLS to Cloud SQL. `modules/cloudsql` sets `ssl_mode = "ENCRYPTED_ONLY"` (infra#87, PR #205), so the instance refuses a plaintext connection. QA shares dev's instance. Order: (1) the env `POSTGRES_SSL=verify`, `POSTGRES_SSL_CA` and `POSTGRES_SSL_SERVERNAME` is applied to every Cloud Run unit that connects (infra#194, PR #198); (2) the app build that verifies TLS on every Postgres pool (ecofolk#1480, PR ecofolk#1487) is running in the API service and in the migrate and check-config job images, and the same two hold for any deployed QA service or job; (3) only then merge #205, which auto-applies dev (not between 22:15 and 04:45 CT, while dev's database is stopped). Applying before (1) and (2) breaks those database connections. Dev: #205 is merged (a2bededc) and applied. | #87, #194, ecofolk#1480; `modules/cloudsql/main.tf` (`ssl_mode`) | local coder (PRs), Deployer (deploy, apply) | infra#194 applied; the ecofolk#1480 build deployed | `gcloud sql instances describe ecofolk-pg --project=ecofolk-dev --format='value(settings.ipConfiguration.sslMode)'` prints `ENCRYPTED_ONLY`; the API's `/health` still returns 200 and a request that reads the database still succeeds |
| Q10 | First real QA deploy (ef#408): `allUsers` → `roles/run.invoker` on `ecofolk-api-qa`, and the deploy sets the service's database, user and media prefix from `environments/qa` outputs (L-RUN). | `environments/qa/main.tf:30` | Deployer (deploy), local coder (invoker binding) | Q2–Q6; the real image | `gcloud run services get-iam-policy ecofolk-api-qa --region=<region> --project=ecofolk-dev --format='value(bindings.role)'` includes `roles/run.invoker`; an unauthenticated `curl -fsS https://<qa-api-host>/health` returns 200 |
| Q11 | QA's migrate SA as a `CLOUD_IAM_SERVICE_ACCOUNT` database user on dev's instance, with rights on `ecofolk_qa` only (L-SQL; the exact steps are in #145's PR). QA environment, not the launch path. | `environments/qa/main.tf:118` | Deployer (at ef#408) | Q1, Q3 | `gcloud sql users list --instance=<dev-instance> --project=ecofolk-dev --format='value(name,type)'` shows the SA with type `CLOUD_IAM_SERVICE_ACCOUNT`; its grants cover `ecofolk_qa` only |

---

## prod

`ecofolk-prod` stays unlinked from billing until go-live, and no workflow plans or applies
`environments/prod` (`ci.yml` only validates it; `scripts/check-workflows.sh` rule 5).

| # | Step | Source | Who | Needs | Verify |
| - | - | - | - | - | - |
| P1 | DNS and registrar: fill `docs/dns-and-certs.md` §4 (domain name, registrar A or B, API path 2.2a or 2.2b). It is blank on purpose. The prod web host (`var.web_host`, no default) follows from it. | `docs/dns-and-certs.md` §4; ecofolk#670; `environments/prod/variables.tf:19` | **Andy** | The registrar account; the domain | §4's table has a Choice, Decided by and Date in every row |
| P2 | Link billing to `ecofolk-prod`. | issue #146; `README.md:50` | **Andy** | The billing account | `gcloud billing projects describe ecofolk-prod --format='value(billingEnabled)'` prints `True` |
| P3 | Name the prod apply route: who runs it, from where, as which identity. No workflow applies prod, and nothing on `main` says who does. | `environments/prod/main.tf:4` (comment, not a marker); `scripts/check-workflows.sh` rule 5 | **Andy** | — | The route is written down (an issue or the runbook) before P11 |
| P4 | Create the prod state bucket out of band (Montréal, private, versioned, like dev's). | `environments/prod/main.tf:24` | local coder | P2 | `gcloud storage buckets describe gs://<bucket> --format='value(location,versioning_enabled)'` prints `NORTHAMERICA-NORTHEAST1` and `True` |
| P5 | Infra PR: uncomment the `backend "gcs"` block (prefix `prod`) in `environments/prod/main.tf`; the bucket is supplied at init, as for dev, never committed. | `environments/prod/main.tf:24` | local coder | P4 | CI `validate` green on the PR; `terraform -chdir=environments/prod init -backend-config="bucket=<bucket>"` succeeds locally |
| P6 | tf-apply gets `roles/compute.networkAdmin` and `roles/servicenetworking.networksAdmin` on `ecofolk-prod` (or a role that includes them) before the first apply. | `modules/network/main.tf:16` | local coder | P2, P3 (which identity) | `gcloud projects get-iam-policy ecofolk-prod --flatten='bindings[].members' --filter='bindings.role:networkAdmin OR bindings.role:networksAdmin' --format='value(bindings.role)'` shows both |
| P7 | Create the API runtime SA (`var.api_service_account_id`) in `ecofolk-prod` with **no roles**; grant tf-apply `roles/iam.serviceAccountUser` on that one SA only (L-RUN items 1–2). Without it the first apply 403s on `actAs` (#19). | `environments/prod/main.tf:146`, `modules/cloudrun_api/main.tf:22` | local coder | P2 | As Q1, with `--project=ecofolk-prod` |
| P8 | Create `ops-scheduler` in `ecofolk-prod` with `roles/cloudsql.viewer` on the project; grant tf-apply `roles/iam.serviceAccountUser` on that one SA (L1(a) items 1–2). | `environments/prod/main.tf:75`, `modules/cloudsql/export.tf:19` | local coder | P2 | `gcloud iam service-accounts get-iam-policy <ops-scheduler-sa> --project=ecofolk-prod --format='value(bindings.role)'` shows `roles/iam.serviceAccountUser` |
| P9 | L-ALERT for prod: the email notification channel, made by hand in `ecofolk-prod`; the two log filters from the app's real log fields (plus a structured log event where a failure isn't logged distinctly). All three reach the prod apply as inputs, never as a committed tfvars. | `modules/monitoring/alerts.tf:27` | Andy (channel), local coder (filters) | The alert address (Andy's; never in this repo) | `gcloud beta monitoring channels list --project=ecofolk-prod --format='value(name,type)'` shows one `email` channel; the prod plan shows both log-based metrics with non-empty filters |
| P10 | Confirm the prod Cloud SQL tier (cost review). Not a grep hit: the comment reads `go-live:`, not `TODO(go-live)`. | `environments/prod/main.tf:83` | **Andy** | `docs/cost-model.md` | The comment is resolved in a PR (tier kept or changed) |
| P10a | **Done 2026-12-08** (infra#219 sitting 2; verified in ecofolk#1507). The migrate SA and the sweep invoker SA exist in `ecofolk-prod`, created keyless, no roles. Supplying their emails is P11's input (tfvars file outside the repo), not a separate step. | `environments/prod/main.tf:209`, `environments/prod/main.tf:266`, `environments/prod/variables.tf:27`, `environments/prod/variables.tf:34` | — | — | `gcloud iam service-accounts list --project=ecofolk-prod --format='value(email)'` lists `ecofolk-migrate@…` and `sweep-invoker@…`; `gcloud iam service-accounts keys list --iam-account=<sa> --managed-by=user --project=ecofolk-prod` is empty for each |
| P11 | First prod plan, then apply, from `main`, by P3's route. | issue #12; `README.md` (*Plan and apply*); inputs `var.migrate_service_account_email`, `var.sweep_invoker_service_account_email` (ecofolk#1507, tfvars outside the repo) | Deployer | P1 (`web_host`), P3–P10a | The apply ends clean; `terraform -chdir=environments/prod output sql_connection_name` prints a value |
| P11b | Second attended prod plan (`-out`) and apply, **before the first prod deploy**, with `api_secret_names` set to all three names and with `contact_url` and `nominatim_base_url` set; the plan is refused if a secret is listed without both. Then `roles/run.developer` for `ecofolk-deploy` on the job `ecofolk-check-config` ONLY. | ecofolk-infra#246; `environments/prod/main.tf:244` | Andy (the two values, ecofolk#400), Deployer (apply), local coder (grant) | P14, P18; ecofolk#400's two values | The apply ends clean; `gcloud run jobs get-iam-policy ecofolk-check-config --region=<region> --project=ecofolk-prod --format='value(bindings.role)'` shows `roles/run.developer` |
| P11c | After P11 creates the job, **before row B2 merges** (the deploy owning the invite job's image), and before the first prod deploy: `roles/run.developer` for `ecofolk-deploy` on the job `ecofolk-invite` ONLY, via `gcloud run jobs add-iam-policy-binding ecofolk-invite --region=<region> --project=ecofolk-prod --member=serviceAccount:<ecofolk-deploy-sa> --role=roles/run.developer`. The Deployer writes the paste; ef-qa QAs it. Dev's twin: `environments/dev/main.tf:294`. | `environments/prod/main.tf:242` | **Andy** (Cloud Shell), Deployer (writes the paste) | P11 (creates the job) | `gcloud run jobs get-iam-policy ecofolk-invite --region=<region> --project=ecofolk-prod --format='value(bindings.role,bindings.members)'` shows that one `roles/run.developer` binding for `ecofolk-deploy`; and `gcloud projects get-iam-policy ecofolk-prod --flatten='bindings[].members' --filter='bindings.role=roles/run.developer AND bindings.members:<ecofolk-deploy-sa>' --format='value(bindings.role)'` prints nothing (no project-level grant) |
| P12 | Conditional: if the first apply 403s on Cloud SQL (`cloudsql.instances.*`), it goes to the Architect and the narrowest role is added locally; if it 403s on `identitytoolkit.config.*`, add `roles/identitytoolkit.admin` on the project. Nothing to do if no 403. | `modules/cloudsql/main.tf:21`, `modules/auth/main.tf:16`, `modules/web_hosting/main.tf:18` (Firebase Hosting: `roles/firebase.admin`, or `roles/firebasehosting.admin` for the site alone) | local coder | P11's result | Re-run of the apply ends clean |
| P13 | Grant the prod Cloud SQL instance's own service account (output `instance_service_account_email`) `roles/storage.objectAdmin` on `ecofolk-prod-sql-exports` only (L1(a) item 3), **before** the 05:15 CT export job's first run (runbook §5). | `modules/cloudsql/export.tf:19` (item 3) | local coder | P11 | `gcloud storage buckets get-iam-policy gs://ecofolk-prod-sql-exports --format='value(bindings.role)'` includes `roles/storage.objectAdmin`; check the grant, not the plan |
| P14 | L-SQL for prod: the app's DB user (password into Secret Manager, never Terraform), and the IAM DB user for the runtime SA with `roles/cloudsql.client` and `roles/cloudsql.instanceUser` on the project. | `modules/cloudsql/main.tf:24` | local coder | P7, P11; a 1Password item for the prod DB password (Andy) | `gcloud sql users list --instance=ecofolk-pg --project=ecofolk-prod --format='value(name,type)'` shows both users |
| P15 | `roles/storage.objectUser` (NOT objectAdmin; #164) for the API runtime SA on the prod media bucket only (L-RUN, ecofolk#890). Upload, read, list and delete are all the API does; it needs no object or managed-folder IAM admin. No HMAC key. | `environments/prod/main.tf:387`, `modules/media_bucket/main.tf:19` | local coder | P7, P11 | `gcloud storage buckets get-iam-policy gs://ecofolk-prod-media --flatten='bindings[].members' --format='value(bindings.role,bindings.members)' \| grep -F 'serviceAccount:ecofolk-api@<prod-project>.iam.gserviceaccount.com'` prints exactly one line, with role `roles/storage.objectUser`: objectUser present **and** objectAdmin absent |
| P16 | `roles/artifactregistry.writer` on `ecofolk-images` for the image-push identity, and `roles/artifactregistry.reader` on it for the Cloud Run service agent. | `modules/artifact_registry/main.tf:14` | local coder | P11 | `gcloud artifacts repositories get-iam-policy ecofolk-images --location=<region> --project=ecofolk-prod --format='value(bindings.role)'` shows both roles |
| P17 | **Done.** `environments/prod` calls `modules/secrets`, `modules/web_hosting`, `modules/migrate_job`, `modules/idle_sit_sweep` and `modules/sync_usgs_water` (ecofolk-infra#143), and `modules/check_config_job` (ecofolk-infra#246). P11 creates the secret containers. "Not in the prod root (P17)" below predates this. | ecofolk-infra#143, #246 | — | — | `terraform -chdir=environments/prod test` passes |
| P18 | Prod secret VALUES (ecofolk#936), before P11b: one version per container (`POSTGRES_PASSWORD`, `POSTGRES_INGEST_PASSWORD`, `NOAA_CDO_TOKEN`), then `roles/secretmanager.secretAccessor` for the runtime SA on each named secret only (L-RUN, ecofolk#890), and for the migrate SA on `POSTGRES_INGEST_PASSWORD`. P11 maps no secret on the API (`api_secret_names` defaults to `[]`), so P11 does not wait on this. | `modules/secrets/main.tf:16`, `modules/secrets/main.tf:18` | Andy (values), local coder (versions, grants) | P11 (creates the containers); a 1Password item per secret name | As Q5, with `--project=ecofolk-prod` |
| P19 | Email-enumeration protection on in `ecofolk-prod`, right after the first `modules/auth` apply. | ecofolk#786 | local coder | P11 | As Q7, for `ecofolk-prod` |
| P20 | OAuth providers in `ecofolk-prod` (L-AUTH), as Q8. | `modules/auth/main.tf:10` | Andy (accounts, OAuth clients), local coder (IdP config) | Q8's accounts; prod redirect URIs from P1's domain | As Q8, in the prod project |
| P21 | TLS to Cloud SQL on the prod instance. Q9's module change covers prod too: before the prod apply that carries it, the prod API and its jobs must run the ecofolk#1480 build with the infra#194 env (`environments/prod` sets it). | #87, #194, ecofolk#1480 | Deployer | Q9 | As Q9, with `--project=ecofolk-prod` |
| P22 | First real prod deploy (ef#408): `allUsers` → `roles/run.invoker` on the prod API service, and `roles/cloudsql.client` for the runtime SA (ef#399) (L-RUN "later" items). | `environments/prod/main.tf:146` (later items) | Deployer (deploy), local coder (bindings) | P11–P21 | As Q10, for the prod service; unauthenticated `curl -fsS https://<api-host>/health` returns 200; the uptime checks go green |
| P23 | The outbound-API safety block must land before ecofolk#400 enables any Cloud Scheduler job: ecofolk#1345, #1346, #1347, #1348 and #1349. Not a grep hit: it comes from the triage, not a code comment. | homeass#4849 Architect triage, https://github.com/rosebud785/homeass/issues/4849#issuecomment-6808429939 | Deployer (checks they are merged) | The five ecofolk issues merged | Each of the five issues is closed or its PR is merged to `main` before the first Scheduler job is enabled |
| P24 | At prod go-live, record a smoke test from prod for every EcoFolk integration before its Scheduler job is enabled (`docs/standards/EXTERNAL_API_SAFE_USE.md` condition 5 in the homeass repo, first scheduling from a new host). Keep it to a handful of requests per provider and watch the response. | homeass#4849 Architect triage, https://github.com/rosebud785/homeass/issues/4849#issuecomment-6808429939 | Deployer | P22; P23 | Per integration, a comment on ecofolk#400 (or its go-live issue) linking the observed run; the Scheduler job is enabled only after it |

---

## Dev only (not a qa or prod step)

These hits are in modules or blocks only `environments/dev` calls (`environments/prod/main.tf:11`: dev-only
modules refuse a `*-prod` project). They are listed so the grep count adds up. If P17 brings a module to
prod, its follow-up becomes a prod row.

| Hit | What | Why not qa/prod |
| - | - | - |
| `environments/dev/main.tf:64` | dev twin of P16 |
| `environments/dev/main.tf:82` | dev twin of P8 |
| `environments/dev/main.tf:102`, `modules/sql_off_hours/main.tf:25`, `modules/sql_off_hours/README.md:23` | `ops-scheduler` gets `roles/cloudsql.editor` on `ecofolk-dev` for the off-hours stop | Dev only, never prod (#14) |
| `environments/dev/main.tf:255`, `modules/migrate_job/main.tf:19` | Migrate job SA and grants (ecofolk#1169) | Not in the prod root (P17) |
| `environments/dev/main.tf:320`, `modules/idle_sit_sweep/main.tf:16`, `modules/idle_sit_sweep/README.md:40` | `sweep-invoker` SA, actAs, ef#395 inventory line | Not in the prod root (P17) |
| `environments/dev/main.tf:341`, `modules/sync_usgs_water/main.tf:15`, `modules/sync_usgs_water/README.md:25` | App side: `/internal/sync-usgs-water` accepts the invoker's email and audience (ecofolk#1092) | Not in the prod root (P17) |
| `environments/dev/main.tf:470`, `modules/billing_killswitch/main.tf:20`, `:22`, `:24`, `modules/billing_killswitch/README.md:55` | Dev budget, kill-switch SA and its grants (L1(b)) | Dev only, never prod (#15) |
| `environments/dev/main.tf:494` | dev twin of P9 |
| `modules/web_hosting/main.tf:18` | P12 (Firebase Hosting variant) |

---

## Source index

Every line the grep prints, once, in the grep's order.

| Hit | Goes to |
| - | - |
| `CONTRIBUTING.md:14` | reference: the convention itself |
| `docs/runbook.md:322` | reference: restore drill prerequisite, points at L1(a) (P8, P13) |
| `docs/runbook.md:324` | reference: restore drill prerequisite, points at the restore script's list |
| `environments/dev/main.tf:64` | dev twin of P16 |
| `environments/dev/main.tf:82` | dev twin of P8 |
| `environments/dev/main.tf:102` | dev only (`sql_off_hours`) |
| `environments/dev/main.tf:186` | Q1 (items 1–2), Q6 (item 3) |
| `environments/dev/main.tf:229` | dev twin of P11b |
| `environments/dev/main.tf:255` | dev twin of P10a |
| `environments/dev/main.tf:294` | dev twin of P11c |
| `environments/dev/main.tf:320` | dev twin of P10a |
| `environments/dev/main.tf:341` | reference: app side, no IAM (dev twin; prod calls it too) |
| `environments/dev/main.tf:410` | Q5 |
| `environments/dev/main.tf:412` | Q5 |
| `environments/dev/main.tf:438` | Q4 |
| `environments/dev/main.tf:470` | dev only (`billing_killswitch`) |
| `environments/dev/main.tf:494` | dev twin of P9 |
| `environments/prod/main.tf:75` | P8 |
| `environments/prod/main.tf:146` | P7 (items 1–2), P22 (later items) |
| `environments/prod/main.tf:174` | P11b |
| `environments/prod/main.tf:209` | P10a |
| `environments/prod/main.tf:242` | P11c |
| `environments/prod/main.tf:266` | P10a |
| `environments/prod/main.tf:349` | P18 |
| `environments/prod/main.tf:350` | P18 |
| `environments/prod/main.tf:387` | P15 |
| `environments/prod/variables.tf:27` | P10a |
| `environments/prod/variables.tf:34` | P10a |
| `environments/qa/main.tf:28` | Q2 |
| `environments/qa/main.tf:30` | Q10 |
| `environments/qa/main.tf:118` | Q11 |
| `modules/artifact_registry/main.tf:14` | P16 |
| `modules/auth/main.tf:16` | P12 |
| `modules/billing_killswitch/README.md:55` | dev only (`billing_killswitch`) |
| `modules/billing_killswitch/main.tf:20` | dev only (`billing_killswitch`) |
| `modules/billing_killswitch/main.tf:22` | dev only (`billing_killswitch`) |
| `modules/billing_killswitch/main.tf:24` | dev only (`billing_killswitch`) |
| `modules/cloudrun_api/main.tf:22` | P7 |
| `modules/cloudsql/README.md:52` | reference: output description, points at L1(a) item 3 (P13) |
| `modules/cloudsql/export.tf:19` | P8 (items 1–2), P13 (item 3) |
| `modules/cloudsql/main.tf:21` | P12 |
| `modules/cloudsql/main.tf:24` | P14 |
| `modules/cloudsql/outputs.tf:23` | reference: output description, points at L1(a) item 3 (P13) |
| `modules/idle_sit_sweep/README.md:40` | P10a (module comment) |
| `modules/idle_sit_sweep/main.tf:16` | P10a (module comment) |
| `modules/media_bucket/main.tf:19` | P15 |
| `modules/media_bucket/tests/media_bucket.tftest.hcl:118` | reference: test asserts the comment at `modules/media_bucket/main.tf:19` (P15) |
| `modules/media_bucket/tests/media_bucket.tftest.hcl:124` | reference: test asserts the comment at `modules/media_bucket/main.tf:19` (P15) |
| `modules/migrate_job/README.md:10` | reference: points at `modules/migrate_job/main.tf:19` (P10a) |
| `modules/migrate_job/main.tf:19` | P10a (module comment) |
| `modules/monitoring/alerts.tf:27` | P9 |
| `modules/monitoring/dashboard.tf:23` | reference: says the module is not wired into dev; it is (`environments/dev/main.tf:497`, #90), and prod passes the inputs |
| `modules/monitoring/uptime.tf:15` | reference: same as `dashboard.tf:23`; prod's `web_host` is P1 |
| `modules/network/main.tf:16` | P6 |
| `modules/secrets/main.tf:16` | P18 |
| `modules/secrets/main.tf:18` | P18 |
| `modules/sql_database/README.md:5` | reference: points at L-SQL (Q2) |
| `modules/sql_database/main.tf:17` | Q2 |
| `modules/sql_database/outputs.tf:6` | reference: points at L-SQL (Q2) |
| `modules/sql_off_hours/README.md:23` | dev only (`sql_off_hours`) |
| `modules/sql_off_hours/main.tf:25` | dev only (`sql_off_hours`) |
| `modules/sync_health/README.md:18` | reference: app side, no IAM |
| `modules/sync_health/main.tf:20` | reference: app side, no IAM |
| `modules/sync_inaturalist/README.md:25` | reference: app side, no IAM |
| `modules/sync_noaa_weather/README.md:25` | reference: app side, no IAM |
| `modules/sync_soils/README.md:25` | reference: app side, no IAM |
| `modules/sync_usgs_water/README.md:25` | reference: app side, no IAM |
| `modules/sync_usgs_water/main.tf:15` | reference: app side, no IAM |
| `modules/web_hosting/main.tf:18` | P12 (Firebase Hosting variant) |
| `scripts/restore-from-export.sh:36` | reference: restore drill grants (runbook §3), not a go-live step |
