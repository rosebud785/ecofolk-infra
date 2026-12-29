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
| Q4 | `roles/storage.objectUser` (NOT objectAdmin; #164) for dev's runtime SA on dev's media bucket only. QA writes under `qa/` in that bucket as the same SA (L-RUN, ecofolk#890). The one-time removal of the earlier objectAdmin grant is runbook §9. | `environments/dev/main.tf:453` | local coder | Q1 | `gcloud storage buckets get-iam-policy gs://ecofolk-dev-media --flatten='bindings[].members' --format='value(bindings.role,bindings.members)' \| grep -F 'serviceAccount:ecofolk-api@<dev-project>.iam.gserviceaccount.com'` prints exactly one line, with role `roles/storage.objectUser`: objectUser present **and** objectAdmin absent |
| Q5 | Dev's secret VALUES: one version per container (ecofolk#936), then `roles/secretmanager.secretAccessor` for the runtime SA on each named secret only (L-RUN, ecofolk#890). QA's service takes no `secret_env` today; these are the project's secrets QA would read. | `environments/dev/main.tf:424`, `environments/dev/main.tf:426` | Andy (values), local coder (versions, grants) | A 1Password item per secret name (`modules/secrets/variables.tf` lists the names) | `gcloud secrets versions list <SECRET_NAME> --project=ecofolk-dev --format='value(name,state)'` shows one `ENABLED`; never `access` a version to check it |
| Q6 | `roles/cloudsql.client` for dev's runtime SA (L-RUN item 3, ef#399), before QA's API connects to dev's instance. | `environments/dev/main.tf:186` (item 3) | local coder | Q1 | `gcloud projects get-iam-policy ecofolk-dev --flatten='bindings[].members' --filter='bindings.role=roles/cloudsql.client' --format='value(bindings.role)'` is non-empty |
| Q7 | Email-enumeration protection on (`emailPrivacyConfig.enableImprovedEmailPrivacy`), set out of band: not in the provider's schema. Project-level, so QA shares dev's. | ecofolk#786; `modules/auth/README.md` (*Set out of band*) | local coder | Local credentials on `ecofolk-dev` | GET `https://identitytoolkit.googleapis.com/admin/v2/projects/ecofolk-dev/config` with a bearer token and print only `.emailPrivacyConfig.enableImprovedEmailPrivacy` (jq): `true` |
| Q8 | OAuth providers (Google, then Apple, Facebook); email/password is off by Terraform (#221), applied from `local-only/` or by hand (L-AUTH). Each client secret lives in Secret Manager, never in Terraform. | `modules/auth/main.tf:12`; `modules/auth/README.md` (*Sign-in providers*) | Andy (developer accounts, OAuth clients), local coder (IdP config) | Google OAuth client; Apple and Facebook developer accounts; a 1Password item per client secret | Firebase console, Authentication → Sign-in method lists each provider enabled; `modules/auth` tests still pass (no IdP resource in the repo) |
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
| P2 | Link billing to `ecofolk-prod`. | issue #146; `README.md:53` | **Andy** | The billing account | `gcloud billing projects describe ecofolk-prod --format='value(billingEnabled)'` prints `True` |
| P3 | **Done 2026-12-26** (ecofolk-infra#284; ruled on infra#219, 2026-12-08). The prod apply route is written down: Andy, in Cloud Shell, with his own credentials, an attended plan then typed APPLY of the saved plan file. See `docs/runbook.md` §12. | `environments/prod/main.tf:4` (comment, not a marker); `scripts/check-workflows.sh` rule 5 | **Andy** | — | The route is written down (an issue or the runbook) before P11 |
| P4 | Create the prod state bucket out of band (Montréal, private, versioned, like dev's). | `environments/prod/main.tf:24` | local coder | P2 | `gcloud storage buckets describe gs://<bucket> --format='value(location,versioning_enabled)'` prints `NORTHAMERICA-NORTHEAST1` and `True` |
| P5 | Infra PR: uncomment the `backend "gcs"` block (prefix `prod`) in `environments/prod/main.tf`; the bucket is supplied at init, as for dev, never committed. | `environments/prod/main.tf:24` | local coder | P4 | CI `validate` green on the PR; `terraform -chdir=environments/prod init -backend-config="bucket=<bucket>"` succeeds locally |
| P6 | Check that the applier, Andy's owner account (P3, `docs/runbook.md` §12), holds `roles/owner` on `ecofolk-prod`. That covers `roles/compute.networkAdmin` and `roles/servicenetworking.networksAdmin`, so there is no grant. | `modules/network/main.tf:16` | local coder | P2, P3 (§12) | `gcloud projects get-iam-policy ecofolk-prod --flatten='bindings[].members' --filter='bindings.role=roles/owner' --format='value(bindings.members)'` lists Andy's account |
| P7 | Create the API runtime SA (`var.api_service_account_id`) in `ecofolk-prod`, holding no role from this row. Its only project-level role here is the custom role `ecofolkAuthUserManager`, which runbook §6 grants for prod sign-in. The applier must be able to act as it, or the first apply 403s on `actAs` (#19). Andy's owner account (P3, §12) can, so there is no `roles/iam.serviceAccountUser` grant (L-RUN items 1–2). | `environments/prod/main.tf:146`, `modules/cloudrun_api/main.tf:22` | local coder | P2, P3 (§12) | `gcloud iam service-accounts list --project=ecofolk-prod --format='value(name)'` lists it, and `gcloud projects get-iam-policy ecofolk-prod --flatten='bindings[].members' --filter='bindings.members:<api-sa>' --format='value(bindings.role)'` prints exactly `projects/ecofolk-prod/roles/ecofolkAuthUserManager` and nothing else (the roles P14 adds later are not in scope for this row) |
| P8 | Create `ops-scheduler` in `ecofolk-prod`; on the project, give it only the custom role `ecofolkSqlExporter` (exactly `cloudsql.instances.get` and `cloudsql.instances.export`; not `roles/cloudsql.viewer`, which does not allow an export); the applier is Andy's owner account (P3, §12), which can already act as that SA, so no `roles/iam.serviceAccountUser` grant (L1(a) items 1–2). | `environments/prod/main.tf:75`, `modules/cloudsql/export.tf:19` | local coder | P2, P3 (§12) | `gcloud projects get-iam-policy ecofolk-prod --flatten='bindings[].members' --filter='bindings.members:<ops-scheduler-sa>' --format='value(bindings.role)'` prints only `projects/ecofolk-prod/roles/ecofolkSqlExporter`; and `gcloud iam roles describe ecofolkSqlExporter --project=ecofolk-prod --format='value(includedPermissions)'` lists `cloudsql.instances.export` and `cloudsql.instances.get`, nothing else |
| P9 | L-ALERT for prod: the email notification channel, made by hand in `ecofolk-prod`; the two log filters from the app's real log fields (plus a structured log event where a failure isn't logged distinctly). All three reach the prod apply as inputs, never as a committed tfvars. | `modules/monitoring/alerts.tf:27` | Andy (channel), local coder (filters) | The alert address (Andy's; never in this repo) | `gcloud beta monitoring channels list --project=ecofolk-prod --format='value(name,type)'` shows one `email` channel; the prod plan shows both log-based metrics with non-empty filters |
| P10 | Confirm the prod Cloud SQL tier (cost review). Not a grep hit: the comment reads `go-live:`, not `TODO(go-live)`. | `environments/prod/main.tf:83` | **Andy** | `docs/cost-model.md` | The comment is resolved in a PR (tier kept or changed) |
| P10a | **Done 2026-12-08** (infra#219 sitting 2; verified in ecofolk#1507). The migrate SA and the sweep invoker SA exist in `ecofolk-prod`, created keyless, no roles. Supplying their emails is P11's input (tfvars file outside the repo), not a separate step. | `environments/prod/main.tf:209`, `environments/prod/main.tf:266`, `environments/prod/variables.tf:27`, `environments/prod/variables.tf:34` | — | — | `gcloud iam service-accounts list --project=ecofolk-prod --format='value(email)'` lists `ecofolk-migrate@…` and `sweep-invoker@…`; `gcloud iam service-accounts keys list --iam-account=<sa> --managed-by=user --project=ecofolk-prod` is empty for each |
| P11 | First prod plan, then apply, from `main`, by P3's route. | issue #12; `README.md` (*Plan and apply*); inputs `var.migrate_service_account_email`, `var.sweep_invoker_service_account_email` (ecofolk#1507, tfvars outside the repo) | Deployer | P1 (`web_host`), P3–P10a | The apply ends clean; `terraform -chdir=environments/prod output sql_connection_name` prints a value |
| P11b | Second attended prod plan (`-out`) and apply, **before the first prod deploy**, with `api_secret_names` set to all three names and with `contact_url` and `nominatim_base_url` set; the plan is refused if a secret is listed without both. Then `roles/run.developer` for `ecofolk-deploy` on the job `ecofolk-check-config` ONLY. | ecofolk-infra#246; `environments/prod/main.tf:244` | Andy (the two values, ecofolk#400), Deployer (apply), local coder (grant) | P14, P18; ecofolk#400's two values | The apply ends clean; `gcloud run jobs get-iam-policy ecofolk-check-config --region=<region> --project=ecofolk-prod --format='value(bindings.role)'` shows `roles/run.developer` |
| P11c | **Read-only.** Read-back of P11 step 8 C2's grant (`roles/run.developer` for `ecofolk-deploy` on the job `ecofolk-invite` ONLY), at the end of the P11 sitting and **before row B2 merges** (the deploy owning the invite job's image) and before the first prod deploy. This row grants nothing; the grant is P11 step 8 C2. Dev's twin: `environments/dev/main.tf:294`. | `environments/prod/main.tf:242` | Deployer (writes the paste), **Andy** (runs it in the same Cloud Shell) | P11 (creates the job; step 8 C2 grants) | `gcloud run jobs get-iam-policy ecofolk-invite --region=<region> --project=ecofolk-prod --format='value(bindings.role,bindings.members)'` shows that one `roles/run.developer` binding for `ecofolk-deploy`; and `gcloud projects get-iam-policy ecofolk-prod --flatten='bindings[].members' --filter='bindings.role=roles/run.developer AND bindings.members:<ecofolk-deploy-sa>' --format='value(bindings.role)'` prints nothing (no project-level grant) |
| P12 | Conditional: if the first apply 403s on Cloud SQL (`cloudsql.instances.*`), it goes to the Architect and the narrowest role is added locally; if it 403s on `identitytoolkit.config.*`, add `roles/identitytoolkit.admin` on the project; if it 403s on `firebasehosting.sites.create`, add `roles/firebasehosting.admin` on the project (the site alone), and only if it 403s on `firebase.projects.update` (which that role doesn't cover) does it come to the Architect for `roles/firebase.admin`. Narrowest first, the same route as the Cloud SQL case. Nothing to do if no 403. | `modules/cloudsql/main.tf:21`, `modules/auth/main.tf:18`, `modules/web_hosting/main.tf:18` (Firebase Hosting: `roles/firebase.admin`, or `roles/firebasehosting.admin` for the site alone) | local coder | P11's result | Re-run of the apply ends clean |
| P13 | Grant the prod Cloud SQL instance's own service account (output `instance_service_account_email`) `roles/storage.objectAdmin` on `ecofolk-prod-sql-exports` only (L1(a) item 3), **before** the 05:15 CT export job's first run (runbook §5). | `modules/cloudsql/export.tf:19` (item 3) | local coder | P11 | `gcloud storage buckets get-iam-policy gs://ecofolk-prod-sql-exports --format='value(bindings.role)'` includes `roles/storage.objectAdmin`; check the grant, not the plan |
| P14 | L-SQL for prod: the app's DB user (password into Secret Manager, never Terraform), and the IAM DB user for the runtime SA with `roles/cloudsql.client` and `roles/cloudsql.instanceUser` on the project. | `modules/cloudsql/main.tf:24` | local coder | P7, P11; a 1Password item for the prod DB password (Andy) | `gcloud sql users list --instance=ecofolk-pg --project=ecofolk-prod --format='value(name,type)'` shows both users |
| P15 | `roles/storage.objectUser` (NOT objectAdmin; #164) for the API runtime SA on the prod media bucket only (L-RUN, ecofolk#890). Upload, read, list and delete are all the API does; it needs no object or managed-folder IAM admin. No HMAC key. | `environments/prod/main.tf:401`, `modules/media_bucket/main.tf:19` | local coder | P7, P11 | `gcloud storage buckets get-iam-policy gs://ecofolk-prod-media --flatten='bindings[].members' --format='value(bindings.role,bindings.members)' \| grep -F 'serviceAccount:ecofolk-api@<prod-project>.iam.gserviceaccount.com'` prints exactly one line, with role `roles/storage.objectUser`: objectUser present **and** objectAdmin absent |
| P16 | `roles/artifactregistry.writer` on `ecofolk-images` for the image-push identity, and `roles/artifactregistry.reader` on it for the Cloud Run service agent. | `modules/artifact_registry/main.tf:14` | local coder | P11 | `gcloud artifacts repositories get-iam-policy ecofolk-images --location=<region> --project=ecofolk-prod --format='value(bindings.role)'` shows both roles |
| P17 | **Done.** `environments/prod` calls `modules/secrets`, `modules/web_hosting`, `modules/migrate_job`, `modules/idle_sit_sweep` and `modules/sync_usgs_water` (ecofolk-infra#143), and `modules/check_config_job` (ecofolk-infra#246). P11 creates the secret containers. "Not in the prod root (P17)" below predates this. | ecofolk-infra#143, #246 | — | — | `terraform -chdir=environments/prod test` passes |
| P18 | Prod secret VALUES (ecofolk#936), before P11b: one version per container (`POSTGRES_PASSWORD`, `POSTGRES_INGEST_PASSWORD`, `NOAA_CDO_TOKEN`), then `roles/secretmanager.secretAccessor` for the runtime SA on each named secret only (L-RUN, ecofolk#890), and for the migrate SA on `POSTGRES_INGEST_PASSWORD`. P11 maps no secret on the API (`api_secret_names` defaults to `[]`), so P11 does not wait on this. | `modules/secrets/main.tf:16`, `modules/secrets/main.tf:18` | Andy (values), local coder (versions, grants) | P11 (creates the containers); a 1Password item per secret name | As Q5, with `--project=ecofolk-prod` |
| P19 | Email-enumeration protection on in `ecofolk-prod`, right after the first `modules/auth` apply. | ecofolk#786 | local coder | P11 | As Q7, for `ecofolk-prod` |
| P20 | OAuth providers in `ecofolk-prod` (L-AUTH), as Q8. | `modules/auth/main.tf:12` | Andy (accounts, OAuth clients), local coder (IdP config) | Q8's accounts; prod redirect URIs from P1's domain | As Q8, in the prod project |
| P21 | TLS to Cloud SQL on the prod instance. Q9's module change covers prod too: before the prod apply that carries it, the prod API and its jobs must run the ecofolk#1480 build with the infra#194 env (`environments/prod` sets it). | #87, #194, ecofolk#1480 | Deployer | Q9 | As Q9, with `--project=ecofolk-prod` |
| P22a | **The deploy account's access to the one API service.** `roles/run.developer` for `ecofolk-deploy` on the Cloud Run service `ecofolk-api` only, never project-wide (dev has had it since its own B2 step). P11 and P11b/P11c granted it on the jobs only, so the release's `resolve` job was refused `run.services.get` (run 50072564625, 2026-12-17). Called **P23** on infra#219, which is why this row is not numbered P23: that number is already used above. | infra#219: Architect's approval of the paste, <https://github.com/rosebud785/ecofolk-infra/issues/219#issuecomment-7809008129>; EcoFolk QA's pass, <https://github.com/rosebud785/ecofolk-infra/issues/219#issuecomment-7808947817> | local coder (writes the paste), Andy (runs it in Cloud Shell, prod only) | P11b (the service exists); the `allUsers` invoker binding from P22's first half (the public paste, run after P11b and before the first deploy), which the paste expects and stops without. Before P22's deploy: the release's `resolve` job needs it | `gcloud run services get-iam-policy ecofolk-api --project=ecofolk-prod --region=<region> --flatten='bindings[].members' --format='value(bindings.role,bindings.members)'` prints exactly two lines: `allUsers` as `roles/run.invoker` and `ecofolk-deploy` as `roles/run.developer`. The paste ends `P23 DEPLOYROLE DONE`. Wait about 2 minutes before the release run, as Google can take that long to apply it |
| P22b | **The one Firebase web app.** Register one web app named "EcoFolk web" in `ecofolk-prod`, tied by `apiKeyId` to the one browser key that infra#221 restricted, so Google makes no second key. Nothing in Terraform, the runbook or an earlier paste creates it, and the release reads the website's sign-in key from it: run 50076704177 stopped with "expected exactly one Firebase web app in ecofolk-prod". Called **P24** on infra#219. The create is sent once and never retried: an unclear answer is a stop, because the app may exist. | infra#219: Architect's approval, <https://github.com/rosebud785/ecofolk-infra/issues/219#issuecomment-7809501671>; EcoFolk QA's pass, <https://github.com/rosebud785/ecofolk-infra/issues/219#issuecomment-7809580728> | local coder (writes the paste), Andy (runs it in Cloud Shell, prod only) | infra#221's restricted browser key (exactly one key, with its limits); P22a | The Firebase Management API's web app list for `ecofolk-prod` shows exactly one active app, "EcoFolk web", whose `apiKeyId` is that one key, and whose settings name `ecofolk-prod` and include a key (never print the key). The paste ends `P24 WEBAPP DONE`. Undo is the Deployer's word only, and recoverable for 30 days |
| P22 | First real prod deploy (ef#408): `allUsers` → `roles/run.invoker` on the prod API service, and `roles/cloudsql.client` for the runtime SA (ef#399) (L-RUN "later" items). | `environments/prod/main.tf:146` (later items) | Deployer (deploy), local coder (bindings) | P11–P21, **P22a and P22b** (each one's absence stopped a real release run before any build) | As Q10, for the prod service; unauthenticated `curl -fsS https://<api-host>/health` returns 200; the uptime checks go green. **On an empty database the first run stops at `ecofolk-check-config`; that stop is expected, not a failure to escalate.** It has pushed its image by then: do P22c with that stopped run's image, then start a **new** run of the same commit (Architect, infra#272, <https://github.com/rosebud785/ecofolk-infra/issues/272#issuecomment-8002998542>). Once the workflow handles an empty database, P22c and this stop drop out |
| P22c | **The first database setup, once, after the first release stops at the settings check and before a new run.** The release runs `ecofolk-check-config` before `ecofolk-migrate`, and the check signs in as the database user `ecofolk_ingest`, which only the setup (migration 016) creates, so on an empty database the first run (P22) stops there (run 50079332785 on 2026-12-17). **That stop is expected, not a failure to escalate.** It cannot be done ahead of any release: on a brand-new project the image the migrate job runs exists only once a release has pushed it, so the step uses **that stopped run's image**. The paste goes on only if that run's own check log shows the missing ingest sign-in was the only failure and `ecofolk-migrate` has never run in production. It then sets `ecofolk-migrate`'s image to the release's (nothing else on the job changes), runs it **once**, and runs `ecofolk-check-config` once. **A failed setup is never run again, by the paste or by a release, until the Architect rules**; there is no undo. Called **P25** on infra#219. | infra#219: Architect's approval, <https://github.com/rosebud785/ecofolk-infra/issues/219#issuecomment-7809980716>; EcoFolk QA's pass, <https://github.com/rosebud785/ecofolk-infra/issues/219#issuecomment-7810030419> | local coder (writes the paste), Andy (runs it in Cloud Shell, prod only) | P14 (the `ecofolk` user and the migrate IAM user, with `cloudsqlsuperuser`), P18, P22a, P22b, and P22 (the first release, stopped at `ecofolk-check-config`, with its image pushed; its check log is the one the step reads) | `gcloud run jobs executions list --job=ecofolk-migrate --project=ecofolk-prod --region=<region>` shows one execution, succeeded; its log ends `done.`; and the `ecofolk-check-config` log ends `check-config: all checks passed`. The paste ends `P25 FIRST MIGRATE DONE`. Then start a **new** release run of the same commit, never a re-run of a stopped one |
| P23 | The outbound-API safety block must land before ecofolk#400 enables any Cloud Scheduler job: ecofolk#1345, #1346, #1347, #1348 and #1349. Not a grep hit: it comes from the triage, not a code comment. | homeass#4849 Architect triage, <https://github.com/rosebud785/homeass/issues/4849#issuecomment-6808429939> | Deployer (checks they are merged) | The five ecofolk issues merged | Each of the five issues is closed or its PR is merged to `main` before the first Scheduler job is enabled |
| P24 | At prod go-live, record a smoke test from prod for every EcoFolk integration before its Scheduler job is enabled (`docs/standards/EXTERNAL_API_SAFE_USE.md` condition 5 in the homeass repo, first scheduling from a new host). Keep it to a handful of requests per provider and watch the response. | homeass#4849 Architect triage, <https://github.com/rosebud785/homeass/issues/4849#issuecomment-6808429939> | Deployer | P22; P23 | Per integration, a comment on ecofolk#400 (or its go-live issue) linking the observed run; the Scheduler job is enabled only after it |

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
| `environments/dev/main.tf:485`, `modules/billing_killswitch/main.tf:20`, `:22`, `:24`, `modules/billing_killswitch/README.md:55` | Dev budget, kill-switch SA and its grants (L1(b)) | Dev only, never prod (#15) |

### Dev's own calls (the dev twin of a row above)

These hits are in `environments/dev` for a module prod also calls, so the step is real in both; the prod step is the
row named.

| Hit | What | Prod / qa row |
| - | - | - |
| `environments/dev/main.tf:64` | Artifact Registry writer/reader on dev's repo (ecofolk#1109) | P16 |
| `environments/dev/main.tf:82` | `ops-scheduler` and its bindings in dev (L1(a)) | P8 |
| `environments/dev/main.tf:229` | Check-config job grants (ecofolk-infra#169) | P11b |
| `environments/dev/main.tf:255`, `modules/migrate_job/main.tf:19` | Migrate job SA and grants (ecofolk#1169) | P10a |
| `environments/dev/main.tf:294` | Invite job: `roles/run.developer` on that job only (row C); prod's grant is P11 step 8 C2, read back by P11c | P11c |
| `environments/dev/main.tf:320`, `modules/idle_sit_sweep/main.tf:16`, `modules/idle_sit_sweep/README.md:40` | `sweep-invoker` SA, actAs, ef#395 inventory line | P10a |
| `environments/dev/main.tf:341`, `modules/sync_usgs_water/main.tf:15`, `modules/sync_usgs_water/README.md:25` | App side: `/internal/sync-usgs-water` accepts the invoker's email and audience (ecofolk#1092); no IAM here | reference, app side |
| `modules/sync_health/main.tf:20`, `modules/sync_health/README.md:18`, `modules/sync_inaturalist/README.md:25`, `modules/sync_noaa_weather/README.md:25`, `modules/sync_soils/README.md:25` | Same app-side confirmation for the other sync jobs; no IAM here | reference, app side |
| `environments/dev/main.tf:509` | L-ALERT log filters for the dev apply | P9 |

---

## Source index

Every line the grep prints, once, in the grep's order.

| Hit | Goes to |
| - | - |
| `CONTRIBUTING.md:14` | reference: the convention itself |
| `docs/runbook.md:334` | reference: restore drill prerequisite, points at L1(a) (P8, P13) |
| `docs/runbook.md:336` | reference: restore drill prerequisite, points at the restore script's list |
| `environments/dev/main.tf:64` | dev twin of P16 |
| `environments/dev/main.tf:82` | dev twin of P8 |
| `environments/dev/main.tf:102` | dev only (`sql_off_hours`) |
| `environments/dev/main.tf:186` | Q1 (items 1–2), Q6 (item 3) |
| `environments/dev/main.tf:229` | dev twin of P11b |
| `environments/dev/main.tf:255` | dev twin of P10a |
| `environments/dev/main.tf:294` | dev twin of P11c |
| `environments/dev/main.tf:320` | dev twin of P10a |
| `environments/dev/main.tf:341` | reference: app side, no IAM (dev twin; prod calls it too) |
| `environments/dev/main.tf:424` | Q5 |
| `environments/dev/main.tf:426` | Q5 |
| `environments/dev/main.tf:453` | Q4 |
| `environments/dev/main.tf:485` | dev only (`billing_killswitch`) |
| `environments/dev/main.tf:509` | dev twin of P9 |
| `environments/prod/main.tf:75` | P8 |
| `environments/prod/main.tf:146` | P7 (items 1–2), P22 (later items) |
| `environments/prod/main.tf:174` | P11b |
| `environments/prod/main.tf:209` | P10a |
| `environments/prod/main.tf:242` | P11c |
| `environments/prod/main.tf:266` | P10a |
| `environments/prod/main.tf:363` | P18 |
| `environments/prod/main.tf:364` | P18 |
| `environments/prod/main.tf:401` | P15 |
| `environments/prod/variables.tf:27` | P10a |
| `environments/prod/variables.tf:34` | P10a |
| `environments/qa/main.tf:28` | Q2 |
| `environments/qa/main.tf:30` | Q10 |
| `environments/qa/main.tf:118` | Q11 |
| `modules/artifact_registry/main.tf:14` | P16 |
| `modules/auth/main.tf:18` | P12 |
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
| `modules/monitoring/dashboard.tf:23` | reference: says the module is not wired into dev; it is (`environments/dev/main.tf:498`, #90), and prod passes the inputs |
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
