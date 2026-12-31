# EcoFolk production runbook

**Status: DRAFT (ecofolk-infra#27, Architect re-scope 2026-10-09).** Nothing in this document has been
performed. A runbook nobody has run is still a design doc: each procedure becomes real only when the
local session (ecofolk#405) runs it once and fills in its **Performed** line. Until then, every step
here is a plan.

Scope of this draft:

| Procedure | State |
| - | - |
| [Deploy](#1-deploy) | drafted from ecofolk#408's `deploy-dev.sh` (PR ecofolk#1111); never run |
| [Rollback](#2-rollback) | drafted, from gcloud/Firebase docs; never run |
| [Restore](#3-restore-from-the-nightly-export) | drafted, with commands from ecofolk-infra#2 and ecofolk-infra#3 |
| [Rotate](#4-rotate-a-secret-manager-held-credential) | drafted, generic shape |
| [Go-live checklist](#5-go-live-checklist) | ordering rules only; grows as go-live steps are learned |
| [Applying prod Terraform](#12-applying-prod-terraform-ecofolk-infra284) | records the route in use (infra#219, ecofolk#1941); not a drafted plan |

Rules for every procedure:

- **No values in this document, ever.** Placeholders are written `<like-this>`. Secret values, tfvars
  values, project numbers and service-account addresses never go in here, in a ticket, or in a
  terminal log you paste anywhere (this repo is public; see [CONTRIBUTING.md](../CONTRIBUTING.md)).
- **Region:** everything regional is `northamerica-northeast1` (Montréal, ef#391). A command that needs a
  region passes it explicitly.
- **Project:** `<project-id>` is the dev project id from the repo variable `GCP_PROJECT_ID`
  (`environments/dev/variables.tf`). `ecofolk-prod` holds only enabled APIs today: the prod
  stack in `environments/prod/main.tf` (#12) is not applied before go-live, and the project stays unlinked
  from billing until then.
- **Credentials:** these procedures run from a local session with a human's own credentials. Nothing
  here runs in CI, and no pull-request path can reach GCP (README).

---

## 0. What this runbook operates (current `main`)

Names below are the module defaults, as instantiated by `environments/dev/main.tf`.

| Component | Module | Name / key facts |
| - | - | - |
| API | `modules/cloudrun_api/` | Cloud Run v2 service `ecofolk-api`; min 0, max 3 instances; public ingress; Direct VPC egress (private ranges only). Terraform ignores image changes: deploys own the image (ecofolk#408). Env vars are non-secret only; Secret Manager refs come with ef#399. |
| Database | `modules/cloudsql/` | Postgres 16 instance `ecofolk-pg`, database `ecofolk`; ENTERPRISE, `db-f1-micro`, ZONAL; **private IP only**; automated backups on; IAM DB auth on; `deletion_protection` true (Terraform and GCP side). Maintenance Sunday 05:00 CT, backup 05:30 CT, PITR 7 days; nightly export at 05:15 CT to `<project-id>-sql-exports` (ecofolk-infra#2, `export.tf`). `postgis` and `vector` are created by the app's migrations, not here. |
| Media | `modules/media_bucket/` | Bucket `<project-id>-media`, location `NORTHAMERICA-NORTHEAST1`; uniform access, public access prevention enforced; **no versioning**; soft delete 7 days; only lifecycle rule aborts incomplete multipart uploads after 1 day. Retention is the app's (ecofolk#310). |
| Network | `modules/network/` | Custom-mode VPC, one subnet in Montréal, a Private Service Access range and peering for Cloud SQL's private IP. No connector, no NAT, no firewall rules. |
| Images | `modules/artifact_registry/` | Docker repository with cleanup (keep 10 most recent, delete untagged after 7 days). **The module exists but no root calls it yet**, so no repository is created by `main` today. |
| Auth | `modules/auth/` | Firebase Auth, email + password off by default (#221); OAuth providers are local follow-up L-AUTH. |
| DNS and certificates | [docs/dns-and-certs.md](dns-and-certs.md) | Every certificate renews automatically (§3 there). There is **no certificate rotation procedure**: §4 below covers Secret Manager credentials, not TLS. Registrar and API path are still Andy's decision (§4 there). |

### Operating note: API rate limits are per instance

The API's rate-limit store is **per Cloud Run instance** (ef#407 / ecofolk PR #919, 2026-10-09). Each
instance counts on its own, so the effective limit is **up to N× the configured numbers**, where N is
the live instance count:

- dev: N ≤ 3 (`max_instance_count` in `modules/cloudrun_api/`, capped by policy C7);
- prod: N ≤ 5 (the prod cap in `policy/`; no prod Cloud Run service exists yet).

When you read a rate-limit number in an incident, multiply by the instance count at that time before
deciding a limit "didn't work". The configured numbers live in the app repo, not here.

---

## 1. Deploy

**State: DRAFT, never run.** The script is `scripts/deploy/deploy-dev.sh` in the app repo (ecofolk#408, PR
ecofolk#1111, Architect's ruling (c)). It is a **local** pipeline: no GitHub workflow holds a cloud identity
(ecofolk#883), so a human runs it from their own shell in an **announced deploy slot**. Nothing is observed
yet: the first real run fills in §1.4. Items marked *(unobserved)* come from documentation or the script's
own comments, not from a run on this stack.

What the script does, in order:

1. Refuses a dirty tree, or a `HEAD` that is not `origin/main` after a fetch. Only the main tip deploys.
2. **Test gate.** It finds the one merged PR whose merge commit is `HEAD` and requires every **required**
   check of main's branch protection to be `success` on that PR's head. `skipped`, missing or unreadable
   is a refusal. It makes no gcloud, firebase or docker call before this gate passes.
3. Builds the API image `linux/amd64`, tags it with the sha, pushes it, resolves the registry digest and runs
   `gcloud run deploy ecofolk-api --image <repo>@sha256:<digest>`. **By digest, never by tag.** It passes no
   `--set-env-vars`, `--set-secrets`, `--update-*` or `--service-account`: env, secrets and the runtime
   service account are Terraform's (this repo). Terraform ignores image changes, so the two do not fight.
4. `firebase deploy --only hosting` from `packages/web`.
5. A read-only smoke: the new revision is the latest Ready one and holds 100% of traffic with the pushed
   digest; `/health` is ok; `/version` reports this sha; the startup log shows the server listening (so
   the boot-time config guard passed); the web root serves. It prints revision, digest and web version
   **names only**.

### 1.1 Before the slot

The slot is announced and run by Andy (the impersonator, §1.2). It happens only after **all** of these, in
this order:

- [ ] **Kill-switch reads ARMED** (ef#885, L-slot rev 3.1).
- [ ] **infra#117** applied (internal OIDC env and the shared `run.app` base URL).
- [ ] **ef#1108** merged (one OIDC verifier on `/internal`; `SWEEP_TOKEN` deleted).
- [ ] **infra#66** merged (Cloud Run `secretKeyRef` env mapping). Applied before the slot or in it, per the
      announcement.
- [ ] **infra#119** applied (Artifact Registry repo wired into `environments/dev`). Without it the deploy
      has no registry to push to, and the script refuses on an unset `ECOFOLK_AR_REPO`.
- [ ] **ecofolk#1109** done and read back: the keyless `ecofolk-deploy` service account exists with its four
      resource-scoped grants, **zero keys**, and exactly one member holding `serviceAccountTokenCreator` on it.
- [ ] **ecofolk#1112** merged (script hardening: rollback line, site name, temp `DOCKER_CONFIG` cleanup).
- [ ] `deploy-dev.sh` is on `main` (ecofolk#1111) and `HEAD` of your checkout is that exact tip.

### 1.2 Identity

Run it as `ecofolk-deploy`, **impersonated**, from Andy's own account in Cloud Shell. No key file is ever
created or read, and no credential stays on a fleet machine (ecofolk#1109). Set:

```bash
export ECOFOLK_DEPLOY_SA=<deploy-sa>   # the ecofolk-deploy address; not written here
export ECOFOLK_AR_REPO=<repo-id>       # the Artifact Registry repository id (infra#119)
export VITE_API_BASE_URL=<api-url> VITE_FIREBASE_API_KEY=<key> VITE_MAP_TILE_URL=<tile-url>
```

The `VITE_*` values are required: a production web build refuses without them. They are the owner's to
supply in the slot. Never paste them anywhere. The gate reads main's branch protection, which needs a
GitHub identity that can read it (repo admin). Without one the script refuses by design.

### 1.3 Steps

1. **Read what is serving now (slot start, read-only).** Before anything else:

   ```bash
   gcloud run services describe ecofolk-api --region <region> \
     --project=<project-id> --impersonate-service-account=<deploy-sa> \
     --format='value(status.traffic[0].revisionName,spec.template.spec.containers[0].image)'
   ```

   **Expected for slot 1:** the image is Google's `hello` placeholder
   (`us-docker.pkg.dev/cloudrun/container/hello`). No app image has ever been deployed: the module defaults
   to it and ignores image drift (`modules/cloudrun_api`). **If it shows anything else, stop and tell
   Architect**: something deployed outside this runbook. Note the revision name; it is the slot's rollback
   target (§2.2).

2. **Check first.** From a clean checkout at the main tip:

   ```bash
   scripts/deploy/deploy-dev.sh --check
   ```

   It checks every tool is on `PATH` (`git gh docker gcloud firebase npm curl`), runs every refusal, then
   stops before building anything. **Expected:** `gate passed: <sha> is PR #<n>, every required check
   succeeded`, then `--check: stopping before any build or deploy`. Any `REFUSED:` line is the answer; fix it
   and re-run. Do not continue past a refusal.

   **A head whose `PR-body-guards` run was cancelled is refused for good** (a PR body edit that lands at the
   same time as a push cancels it, and a cancelled run never turns green). Recovery: re-run the cancelled
   run on that head, then run the deploy again (ecofolk-infra#209).

   ```bash
   # <head sha> is the PR's head, not the commit being deployed (that one lists nothing)
   gh pr view <n> --repo rosebud785/ecofolk --json headRefOid
   gh run list --repo rosebud785/ecofolk --commit <head sha>   # find the cancelled "PR body guards" run
   gh run rerun <run id> --repo rosebud785/ecofolk
   ```

3. **Pre-flight the build host.** `--check` does not exercise `docker buildx`, and the real run builds with a
   throwaway, empty `DOCKER_CONFIG` that hides per-user plugins in `~/.docker/cli-plugins`. On a host whose
   only buildx lives there the build fails **after** the gate and **before** any push (it fails closed, but
   costs a slot). Check it now:

   ```bash
   DOCKER_CONFIG="$(mktemp -d)" docker buildx version
   ```

   **Expected:** a version line. Measured working on the usual build host (system-wide buildx); **not
   measured in Cloud Shell** *(unobserved)*. If it errors, the buildx plugin must be installed system-wide before the slot.

4. **The real run:**

   ```bash
   scripts/deploy/deploy-dev.sh
   ```

   **Expected final line:** `deployed. revision=<revision> image=<digest> web_version=<name> sha=<sha>`.
   Copy those names (not env values) into §1.4, **and note the revision that was serving before** (§2.2
   step 1 reads it).

5. **Smoke test (ecofolk#410, PR ecofolk#1110).** The script's own smoke is read-only. The fuller smoke
   (sign-in, a sit, a photo upload, read-back, cleanup) is a separate command and has **no trigger yet**
   (deliberately, per the #883/#408 ruling): run it by hand, against the sha just deployed:

   ```bash
   npm run smoke --workspace packages/scripts -- --api <api-url> --web <web-url> --expect-sha <sha>
   ```

   It needs the smoke account's `SMOKE_ID_TOKEN` in the environment (the email/password sign-in mode was
   removed in ecofolk#1667). **Exit 0** all checks passed. **1** a check failed: roll back (§2),
   because the new revision already holds 100% of traffic. **2** bad arguments or settings: nothing ran.
   A 409 on open-sit means the smoke account already has a sit open; the run refuses and touches nothing.
   Smoke-account provisioning is not written yet; until it is, this step cannot be run.

6. **Read-back, names only.** The revision holding 100% of traffic is the one the script printed, with the
   pushed digest:

   ```bash
   gcloud run services describe ecofolk-api --region <region> \
     --project=<project-id> --impersonate-service-account=<deploy-sa> \
     --format='value(status.latestReadyRevisionName,status.traffic[0].percent)'
   ```

   Print named fields only, never the whole service object (ecofolk#891).

### 1.4 Performed

**Performed: <date> by <who>, result**

### 1.5 Known gaps (ef-qa on #1111, Architect's stamp)

- **Unobserved until the first slot:** `firebase-tools` honouring the impersonated token
  (`GOOGLE_OAUTH_ACCESS_TOKEN`), `status.imageDigest` on revisions, and the startup-log "listening" line.
  If the script's smoke refuses on one of these, that is a finding about the script, not about the deploy:
  read the revision with the §1.3 step 6 command before deciding.
- **The registry login token sits on disk** in the throwaway `DOCKER_CONFIG` until the script's exit
  logout. It lasts about an hour; a killed run (SIGKILL) leaves it there until it expires, and the temp
  directory is not removed. Treat the Cloud Shell session as holding a short-lived credential until you've
  closed it (ecofolk#1112 covers the cleanup).
- **Site name:** the script's smoke URL derives from the project id, while `firebase.json` hard-codes
  `ecofolk-dev-web`. They agree for the default project only.
- **No schema step.** The script has no migration step: it deploys the API image and the web bundle and
  nothing else. A schema change is not part of this procedure and is not undone by §2.

## 2. Rollback

**State: DRAFT, never run.** Every command here is from gcloud and Firebase documentation, not run on this
stack *(unobserved)*. The deploy keeps every earlier Cloud Run revision, so the API rolls back by moving
traffic, not by rebuilding.

### 2.1 When

Any of: the smoke (§1.3 step 5) exits 1; the script's own smoke refuses; `/health` or `/ready` is not ok
after the deploy; or the owner says so. The deploy **already moved 100% of traffic** to the new revision, so
roll back first and diagnose afterwards.

### 2.2 API (Cloud Run)

1. **Name the revision to go back to.** Use the one that served before the deploy (read in §1.3 step 1).
   If you didn't note it, list them newest first:

   ```bash
   gcloud run revisions list --service=ecofolk-api --region <region> \
     --project=<project-id> --impersonate-service-account=<deploy-sa> --limit=5 \
     --format='table(metadata.name,metadata.creationTimestamp,status.conditions[0].status)'
   ```

   The newest is the bad one; take the one below it.

2. **Move all traffic to it:**

   ```bash
   gcloud run services update-traffic ecofolk-api --to-revisions=<previous-revision>=100 \
     --region=northamerica-northeast1 --project=<project-id> \
     --impersonate-service-account=<deploy-sa>
   ```

   `roles/run.developer` on the service covers this. **Expected:** the command prints the revision now at
   100%. Re-run the §1.3 step 6 read-back: it should name `<previous-revision>`.

3. **Verify:** `/health` is 200, and `/version` reports the **previous** sha (not the one you deployed).

### 2.3 Web (Firebase Hosting)

Roll the site back to its previous release:

```bash
firebase hosting:rollback --project <project-id>
```

Run it from `packages/web`, with the same impersonated token the script uses (`GOOGLE_OAUTH_ACCESS_TOKEN`).
It asks which site; the site is `ecofolk-dev-web` *(unobserved)*. Verify the web root serves and its version
is the previous one. If the web deploy never ran (the script stopped before it), skip this section.

### 2.4 Caveats

- **Slot 1: rolling back means "not deployed", which is safe.** Cloud Run has only ever served Google's
  `hello` placeholder, so the revision serving before the slot (read in §1.3 step 1) is the placeholder
  carrying the **current** env: each env change Terraform applies (infra#117, infra#66) creates a new
  placeholder revision, and the placeholder ignores env. Before beta opens, with no users, going back to it
  is an acceptable state (Architect, ecofolk-infra#121). Slot 1 does not need roll-forward-only.
- **Slot 2 onwards: the rollback target must postdate the last change to the API's env or secret
  contract.** A revision carries its own env and secret mapping. Any infra change that renames or removes an
  env var or secret (as ef#1108 did with `SWEEP_TOKEN`) makes every earlier app revision unsafe to roll back
  to: that is **roll-forward only**, and the infra PR making the change should announce it. Before using
  §2.2, check the target revision's creation time against the last such change.
- **No revision tags.** Do not add one (`--set-tags`): it edits the service's traffic configuration, which
  Terraform owns. Recording the revision name is enough (ecofolk#1112 makes the script record it).
- **Web, slot 1:** the Hosting rollback target is probably none, or the default page *(inferred, not
  measured)*. Read it at slot start with `firebase hosting:channel:list --site ecofolk-dev-web` and the
  site's releases list, and record what it shows here as measured. If there is no earlier release,
  `hosting:rollback` has nothing to go back to: leave the web as deployed and fix forward.
- **Traffic only.** Rolling back moves traffic; it does not undo a Terraform apply, a schema change or a
  secret rotation. Those have their own procedures (§3, §4).
- **Do not rebuild to roll back.** A rollback is `update-traffic` to a revision that already exists.

### 2.5 Performed

**Performed: <date> by <who>, result**

---

## 3. Restore from the nightly export

**Goal:** bring the database back from a nightly export into a **fresh** Cloud SQL instance, then prove
the restore is usable: both extensions present and expected rows in place.

**Why the export and not the automated backups:** `modules/cloudsql/` has automated backups on, but
automated backups are deleted along with the instance. The nightly export to GCS is the copy that
outlives it (ecofolk-infra#2).

What runs, all on `main`:

- **The export** (ecofolk-infra#2, `modules/cloudsql/export.tf`): Cloud Scheduler job
  `ecofolk-pg-nightly-export` runs at 05:15 America/Chicago and writes the `ecofolk` database to
  `gs://<project-id>-sql-exports/ecofolk.sql.gz`. Every night overwrites the same object. The bucket is
  versioned, so earlier nights are noncurrent versions of it. The one lifecycle rule deletes a noncurrent
  version 21 days after it was superseded, and only once it has at least 7 newer versions. No rule ever
  deletes a live object (ecofolk-infra#96).
- **The restore** (ecofolk-infra#3, `scripts/restore-from-export.sh`): creates database `ecofolk` on a
  target instance, imports the export, checks `postgis` and `vector`, and prints three tables' row counts.
  It does **not** create or delete the target instance, and it does not compare counts: you do both
  (steps 2, 4 and 6 below). Its tests are `scripts/tests/test_restore_from_export.sh`, run against a
  stubbed `gcloud` only.

Run every command below from a clone of this repo, in one shell, after setting the project for that
shell only (the script uses gcloud's own project):

```bash
export CLOUDSDK_CORE_PROJECT=<project-id>
```

### 3.1 Before you start

- [ ] ecofolk-infra#2 and ecofolk-infra#3 are merged **and applied** (both are on `main`), and the
      export's LOCAL FOLLOW-UP L1(a) is done: the `ops-scheduler` service account and the bindings listed
      in `modules/cloudsql/export.tf`. Without them the export job fails and no export exists.
- [ ] The restore's own LOCAL FOLLOW-UP items (header of `scripts/restore-from-export.sh`) are done: read
      on the export bucket for the instance's service account, and Cloud SQL rights for you.
- [ ] You have a local session with your own credentials for `<project-id>`.
- [ ] You've picked a **new** target instance name, `<target-instance>`, different from `ecofolk-pg`.
      Never restore over the live instance in a rehearsal. (The script refuses `ecofolk-pg` and exits 2.)
- [ ] You've picked the **three tables** to count rows in (`<table1>` `<table2>` `<table3>`, plain
      lower-case identifiers, optionally `schema.table`), and you know their expected counts as of the
      export. The script takes the names as arguments; the counts are yours to compare.

### 3.2 Steps

1. **Pick the export.** First confirm the last nightly exports succeeded: they show as `EXPORT`
   operations on the live instance.

   ```bash
   gcloud sql operations list --instance=ecofolk-pg \
     --filter="operationType=EXPORT" --limit=3 \
     --format="table(endTime,status,error.errors[0].code)"
   ```

   Expected: the newest row is from today's (or the last) 05:15 CT run, `status` `DONE`, no error code.
   If the newest run failed, the current object is an older night: check its timestamp below.

   Then list the export object's versions with their times:

   ```bash
   gcloud storage ls --all-versions --long gs://<project-id>-sql-exports/ecofolk.sql.gz
   ```

   Expected: one line per kept night, each `<size> <time> gs://<project-id>-sql-exports/ecofolk.sql.gz#<generation>`.
   The newest line is the live object. Record its time in §3.3 as the export timestamp: it's the restore
   point.

   - **Restoring the latest night (the normal case):** `<export-uri>` is
     `gs://<project-id>-sql-exports/ecofolk.sql.gz`.
   - **Restoring an earlier night** (the latest is bad): copy that version to its own object first, and
     use the copy as `<export-uri>`. The copy is a live object, and no lifecycle rule ever deletes a live
     object (ecofolk-infra#96), so it stays (and bills) until you remove it in step 6. That removal is
     required.

     ```bash
     gcloud storage cp \
       "gs://<project-id>-sql-exports/ecofolk.sql.gz#<generation>" \
       gs://<project-id>-sql-exports/restore/ecofolk-<yyyymmdd>.sql.gz
     ```

2. **Create the fresh target instance.** It mirrors `ecofolk-pg` (`modules/cloudsql/main.tf`): Postgres 16,
   ENTERPRISE, `db-f1-micro`, ZONAL, private IP only on the `ecofolk` VPC (`modules/network/`), IAM
   database auth on, in Montréal. Two deliberate differences: it has the Cloud SQL **Data API** allowed,
   because the script runs its checks through `gcloud sql instances execute-sql`, and it has no deletion
   protection, so step 6 can remove it.

   ```bash
   gcloud sql instances create <target-instance> \
     --region=northamerica-northeast1 \
     --database-version=POSTGRES_16 --edition=enterprise --tier=db-f1-micro \
     --availability-type=zonal \
     --no-assign-ip --network=ecofolk \
     --database-flags=cloudsql.iam_authentication=on \
     --data-api-access=ALLOW_DATA_API
   ```

   Expected: gcloud waits, then lists the new instance with `STATUS` `RUNNABLE`. Record "Target instance
   ready" in §3.3.

   Confirm the target reads the export as the same service account the export bucket was granted to
   (Cloud SQL uses one service account per project). This compares the two without printing either
   address:

   ```bash
   [ "$(gcloud sql instances describe ecofolk-pg --format='value(serviceAccountEmailAddress)')" = \
     "$(gcloud sql instances describe <target-instance> --format='value(serviceAccountEmailAddress)')" ] \
     && echo "same service account" || echo "DIFFERENT: stop, the import can't read the bucket"
   ```

   Then add yourself as an IAM database user on the target: `execute-sql` connects as your Google
   account, so a database user with that name must exist.

   ```bash
   gcloud sql users create <your-google-account-email> \
     --instance=<target-instance> --type=CLOUD_IAM_USER \
     --database-roles=cloudsqlsuperuser
   ```

   `cloudsqlsuperuser` is there so your user can count rows in tables the import created under another
   owner. This is a throwaway rehearsal instance; never do this on `ecofolk-pg`. Whether that role is
   enough for every restored table is unverified until the first performance: if step 4 fails with
   "could not count rows", note it under **Performed** and raise it on ecofolk#405.

3. **Run the restore** into `<target-instance>`:

   ```bash
   bash scripts/restore-from-export.sh <export-uri> <target-instance> <table1> <table2> <table3>; \
     echo "exit=$?"
   ```

   It runs four stages in order and stops at the first failure:

   ```text
   == restore <export-uri> -> <target-instance> (database ecofolk)
   -- 1/4 create database
   -- 2/4 import
   -- 3/4 extensions
   ok  extension postgis
   ok  extension vector
   -- 4/4 tables
   ok  table <table1> rows=<n>
   ok  table <table2> rows=<n>
   ok  table <table3> rows=<n>
   RESTORE_OK: <target-instance> database ecofolk has postgis and vector, and all 3 tables.
   exit=0
   ```

   (gcloud's own progress lines for the create and the import appear between these.) Record "Import
   finished" in §3.3 when `-- 3/4 extensions` prints.

   **Extension check (the step that matters).** The restore passes only if **both** `postgis` **and**
   `vector` exist in the restored database. One of the two isn't enough: ef#455 found a check that
   passed with only one. The script checks each on its own and prints `ok  extension <name>` for each.
   The app's migrations create both (`modules/cloudsql/` header), so a restore that lacks either one is
   broken, whatever the row counts say. A miss reads:

   ```text
   RESTORE_FAILED: extension vector is missing from ecofolk on <target-instance>
   ```

4. **Row counts.** Compare each `ok  table <name> rows=<n>` line against the count you expected as of the
   export timestamp, and record each in §3.3. The script only proves each table exists and is countable;
   the comparison is yours. A table that doesn't exist reads
   `RESTORE_FAILED: table <name> is missing from ecofolk on <target-instance>`.

5. **Exit status.** The `exit=` line printed straight after the script (step 3's command).
   Expected: `exit=0` with `RESTORE_OK` printed. `exit=1` is a failed restore (the `RESTORE_FAILED:` line
   names the step); `exit=2` is bad arguments, and nothing ran. Record anything other than 0 as a failed
   restore.

6. **Clean up.** The script never deletes anything; you do. If this was a rehearsal, delete the target
   instance so it doesn't bill while idle:

   ```bash
   gcloud sql instances delete <target-instance>
   ```

   gcloud asks you to confirm.

   **Required if step 1 made a copy under `restore/`, rehearsal or not:** remove the copy. Nothing else
   removes it. Pass `--all-versions`: the bucket is versioned, so a plain `rm` only turns the copy into a
   noncurrent version, and the lifecycle rule never deletes that version because it never gets 7 newer
   versions.

   ```bash
   gcloud storage rm --all-versions gs://<project-id>-sql-exports/restore/ecofolk-<yyyymmdd>.sql.gz
   ```

   Then confirm nothing is left under `restore/`:

   ```bash
   gcloud storage ls --all-versions gs://<project-id>-sql-exports/restore/
   ```

   Expected: no objects listed (gcloud may report that the URL matched no objects).

   Then end the shell, or `unset CLOUDSDK_CORE_PROJECT`.

### 3.3 Timings to record

Record wall-clock times (with time zone) as you go. Restore time is the number the Architect needs.

| Mark | Time | Notes |
| - | - | - |
| Export object timestamp (from step 1) | | the restore point: data after this is lost |
| Start (step 2 begins) | | |
| Target instance ready | | |
| Import finished | | |
| Extension check passed | | both `postgis` and `vector` |
| Row counts passed | | table → count |
| End (script exits) | | exit status |
| **Total restore time** (start → end) | | |
| **Data loss window** (export timestamp → incident or start) | | |

### 3.4 Performed

**Performed: <date> by <who>, result**

---

## 4. Rotate a Secret Manager-held credential

**Goal:** replace one credential held in Secret Manager without downtime: add a new version, move the
consumer onto it, then disable the old version. Values are **never** displayed, echoed, logged or
pasted.

This is the generic shape. No secret exists on `main` yet. The secrets themselves, their accessor
bindings and the API's `secret_key_ref` wiring are ef#399 (local). Fill in the specifics per
secret when ef#399 lands.

Placeholders: `<secret-id>` (the Secret Manager secret), `<ENV_NAME>` (the env var the API reads it
as), `<old-version>` and `<new-version>` (version numbers).

### 4.1 Before you start

- [ ] Secret Manager is enabled on the project. **It isn't on `main` today:**
      `secretmanager.googleapis.com` isn't in `modules/project/`'s `enabled_apis`. That's ef#399.
- [ ] The secret exists, with replication pinned to `northamerica-northeast1` (set when the secret is
      created, ef#399, not at rotation).
- [ ] The consumer is the API, Cloud Run service `ecofolk-api` (`modules/cloudrun_api/`), and you know
      which `<ENV_NAME>` and version it references today.
- [ ] You have the new credential from its issuer, and you can revoke the old one there after step 5.

### 4.2 Steps

1. **Note the current state.** List versions and confirm which one is enabled and in use.

   ```bash
   gcloud secrets versions list <secret-id> --project=<project-id>
   ```

   Expected: `<old-version>` is `enabled`. Record its number.

2. **Add the new version without displaying the value or writing it to disk.** Pipe it from your
   password manager straight into `gcloud` on stdin. Never put the value on the command line, since it
   would land in shell history, and don't stage it in a file: `shred` isn't on stock macOS and doesn't
   securely erase on APFS or SSD anyway.

   ```bash
   op read --no-newline "op://<vault>/<item>/<field>" | \
     gcloud secrets versions add <secret-id> --data-file=- --project=<project-id>
   ```

   `--no-newline` matters: without it the stored secret ends in a newline.

   Expected: gcloud reports the new version number. Record it as `<new-version>`. Don't run
   `gcloud secrets versions access`: it prints the value.

3. **Roll the consumer** onto the new version. This creates a new Cloud Run revision that reads it.

   ```bash
   gcloud run services update ecofolk-api \
     --region=northamerica-northeast1 --project=<project-id> \
     --update-secrets=<ENV_NAME>=<secret-id>:<new-version>
   ```

   ⚠️ Drift: if ef#399 puts the secret reference in Terraform (`modules/cloudrun_api/`), a command-line
   update drifts from the code, and the next apply from `main` reverts it. In that case the roll is a
   Terraform change merged to `main`, and this step becomes "merge and apply". Decide which when ef#399
   lands, and rewrite this step to match.

4. **Verify the consumer.** The new revision is ready and serving, and the API answers.

   ```bash
   gcloud run services describe ecofolk-api \
     --region=northamerica-northeast1 --project=<project-id> \
     --format='value(status.latestReadyRevisionName,status.traffic)'
   ```

   Expected: the latest ready revision is the one step 3 created, at 100% traffic. Then exercise the
   path that uses the credential and check it works. (The `/health` endpoint is named in
   [docs/dns-and-certs.md](dns-and-certs.md) §3; whether it touches this credential depends on the
   secret.)

5. **Disable the old version.** Disable it rather than destroy it, so you can undo this step.

   ```bash
   gcloud secrets versions disable <old-version> --secret=<secret-id> --project=<project-id>
   ```

   Expected: `versions list` shows `<new-version>` enabled and `<old-version>` disabled. Then revoke
   the old credential at its issuer.

**Undo, if step 4 fails:** point the consumer back with step 3 using `<old-version>`. If you already
disabled it, re-enable it first:

```bash
gcloud secrets versions enable <old-version> --secret=<secret-id> --project=<project-id>
```

### 4.3 Timings to record

| Mark | Time | Notes |
| - | - | - |
| New version added | | `<new-version>` |
| Consumer revision ready | | revision name |
| Credential path verified | | how |
| Old version disabled | | `<old-version>` |
| Old credential revoked at issuer | | |

### 4.4 Performed

**Performed: <date> by <who>, result**

---

## 5. Go-live checklist

Ordering rules learned the hard way. Each applies to every go-live paste, dev or prod.

- [ ] **A scheduler job must not go live before its destination's IAM.** A paste that SKIPs a gated step
  means the job it feeds stays disabled until that step runs. Before enabling a Cloud Scheduler job
  (or any timed export), confirm that every identity on the path can act: the one the job runs as can
  call the target API, and the one that writes to the destination can write (for a Cloud SQL export
  that is the instance's service account, not the scheduler's).
  Check the grant, not the Terraform plan: for the nightly export, the instance service account needs
  object-create and object-delete on the export bucket (`roles/storage.objectAdmin`; the job overwrites
  the previous night's fixed-name object, so create alone is not enough) before the 05:15 CT job is enabled.
  Verify with `gcloud storage buckets get-iam-policy gs://<project-id>-sql-exports` (add
  `--project=<project-id>`), not by waiting for the first run.
  *Source: ecofolk-infra#135. Four nightly exports failed 2026-10-17 to 2026-10-20 because the instance
  service account lacked object-create on the export bucket until the 2026-10-20 L-slot paste applied
  the gated grant.*

---

## 6. Firebase Auth role for the API runtime service account (ecofolk-infra#170)

IAM is hand-managed (ecofolk-infra#44), so this is a paste, not Terraform. Andy runs it (via the SME).

**Why.** The API verifies tokens with `checkRevoked`, which calls `getUser`, and suspend calls `updateUser`.
`roles/firebaseauth.viewer` can't write and is broader than needed. The custom role `ecofolkAuthUserManager`
holds exactly two permissions: `firebaseauth.users.get` and `firebaseauth.users.update`. It replaces the dev
viewer stopgap (ecofolk#1465).

**Scope.** One role and one grant per GCP project: the dev project (QA runs as dev's runtime SA in the same
project, so it needs nothing more) and `ecofolk-prod`. Set `PROJECT` to the dev project id and run the paste,
then run it again with `PROJECT=ecofolk-prod` (skip step 3 there).

```bash
PROJECT=<project-id>
SA=ecofolk-api@${PROJECT}.iam.gserviceaccount.com   # var.api_service_account_id's value

# 1. Create the role (skipped if it already exists).
gcloud iam roles describe ecofolkAuthUserManager --project="$PROJECT" >/dev/null 2>&1 || \
  gcloud iam roles create ecofolkAuthUserManager --project="$PROJECT" \
    --title="EcoFolk Auth user manager" \
    --permissions=firebaseauth.users.get,firebaseauth.users.update --stage=GA

# 2. Grant it to the runtime SA, in the project only.
gcloud projects add-iam-policy-binding "$PROJECT" \
  --member="serviceAccount:${SA}" \
  --role="projects/${PROJECT}/roles/ecofolkAuthUserManager" --condition=None --format=none

# 3. DEV ONLY, after step 2: remove the ecofolk#1465 stopgap.
gcloud projects remove-iam-policy-binding "$PROJECT" \
  --member="serviceAccount:${SA}" --role=roles/firebaseauth.viewer --condition=None --format=none
```

`--condition=None` matters: the project policy holds conditional bindings, so without it the remove stops at a
prompt and a pasted batch stalls there (ecofolk-infra#190).

`--format=none` matters: both binding commands otherwise print the project's WHOLE IAM policy, every member
included, into your terminal and any paste of it.

**Checks (read the grant, not the plan).**

```bash
gcloud iam roles describe ecofolkAuthUserManager --project="$PROJECT" --format='value(includedPermissions)'
# expect exactly: firebaseauth.users.get;firebaseauth.users.update
gcloud projects get-iam-policy "$PROJECT" --flatten='bindings[].members' \
  --filter="bindings.members:serviceAccount:${SA}" --format='value(bindings.role)'
# expect the custom role listed; in dev, roles/firebaseauth.viewer absent
```

**QA (ef-qa), dev:** suspending a user succeeds; that user's next request is refused; a normal signed-in request
through `checkRevoked` returns 200, not 503.

**Performed: <date> by <who>, result**

---

## 7. Session-triggered app deploy (ecofolk-infra#165)

`.github/workflows/deploy-app.yml` replaces the Cloud Shell deploy sittings. `scripts/deploy/deploy-dev.sh` in
ecofolk stays as the break-glass path.

**Run it** (from a session, on this repo's `main`):

```bash
gh workflow run deploy-app.yml -R rosebud785/ecofolk-infra -f env=dev -f sha=<40-hex ecofolk main commit>
```

Four jobs (#177): **resolve** (gate, checkout check, cloud auth, reads the API url and Firebase web key; id-token, no
npm), **build** (the app's `npm ci`, tsc and the web bundle; no id-token, no cloud credentials), **tools** (firebase-tools
from the lockfile in `tools/firebase/`, `npm ci --ignore-scripts`; no id-token, no ecofolk checkout, no app code) and
**deploy** (image, jobs, Cloud Run, Hosting, smoke; id-token, no npm). Only the public web bundle (`dist/`, plain files)
and the tools archive (pinned by a sha256 job output) pass between jobs as artifacts; the image is built in deploy because
an image artifact would publish private source from a public repo.

Dev runs on its own. `env=prod` waits for Andy's Approve on the `gcp-prod` Environment, **three times** per run
(resolve, build and deploy each name it; `tools` names none). Rollback is a re-run with an older main sha; the run
prints the previous serving revision and the one-line traffic rollback.

**A registry 429 on the image build (#304).** The image build retries up to 3 attempts, only on a pull failure (`429 Too Many Requests`, `toomanyrequests` or `unexpected status from GET request` from public.ecr.aws or Docker Hub); any other failure fails at once. A 429 on all 3 attempts: wait 5 minutes, then re-run the failed job once. It happens before credentials, so nothing was deployed.

**What an Approve means.** An Approve on `gcp-prod` for a deploy that runs a migration which changes existing data
(anything beyond adding a new table, column, index or view) is **an approval to change user data**, not only to deploy
code. Say so in the request for that Approve.

**Before the first prod run**, all of these, or step 1 or `resolve` refuses:

- prod applied, and the identity paste below run for `ecofolk-prod`;
- the `gcp-prod` variables and secret set, including `HOSTING_SITE` (prod's Firebase Hosting site, not dev's);
- `scripts/deploy/env/prod.env` merged in ecofolk, with `VITE_FIREBASE_PROJECT_ID` equal to `GCP_PROJECT_ID`;
- two one-off setup steps, each of which stopped the first prod release when missing (2026-12-17, ecofolk-infra#219),
  in `docs/go-live-checklist.md`: P22a (the deploy account's access to the API service) and P22b (the one Firebase
  web app).

**On a brand-new database the first prod run then stops at its settings check, and that stop is expected, not a
failure to escalate.** The check signs in as a database user that only the first database setup creates, and it runs
before migrate. Do that setup (checklist P22c) with the stopped run's image, then start a **new** run of the same
commit, never a re-run of the stopped one (Architect, ecofolk-infra#272).

**What it refuses** (as deploy-dev.sh does): a sha not reachable from ecofolk main; not exactly one merged PR; any
required check that is not SUCCESS on the merged head (SKIPPED refuses); a missing `VITE_*` value or a `demo-*`
project id; a failed check-config or migrate job (the API is then not deployed). It never passes env, secret or
service-account flags to Cloud Run. The old "listening in the startup log" smoke check is dropped (dev logs at warn);
`/health` (migrations checked, none pending), `/version == sha` and the web root replace it.

**Per environment (`gcp-dev`, `gcp-prod`)**

| Kind | Name | Value |
|---|---|---|
| variable | `GCP_PROJECT_ID`, `GCP_REGION` | the project id, `northamerica-northeast1` |
| variable | `GCP_WIF_PROVIDER` | the Workload Identity provider resource name |
| variable | `GCP_DEPLOY_SA` | the `ecofolk-deploy` SA email |
| variable (optional) | `AR_REPO`, `API_SERVICE`, `MIGRATE_JOB`, `CHECK_CONFIG_JOB` | defaults `ecofolk`, `ecofolk-api`, `ecofolk-migrate`, `ecofolk-check-config` |
| variable (prod) | `HOSTING_SITE` | prod's Hosting site id; unset on dev, which uses `firebase.json`'s |
| secret | `ECOFOLK_READ_TOKEN` | fine-grained token on `rosebud785/ecofolk` only: Contents, Pull requests, Metadata, Administration (read only) |

**These are per-environment ONLY, never repository-level** variables or secrets: a repo-level value would be visible to
every environment (and to a future `gcp-prod` before its reviewer gate exists). Set them on the Environment itself.

`gcp-prod` also needs Andy as a required reviewer and deployment branches limited to `main`.

**Identity (a bootstrap paste, section B of the issue; the Deployer writes it, QA checks it before Andy runs it).**
Until it runs the workflow cannot authenticate. It must: add `attribute.workflow_ref` to the provider's mapping; trust
`ecofolk-deploy` only for `deploy-app.yml@refs/heads/main`; narrow `tf-apply`'s trust to `infra-apply.yml@refs/heads/main`
(required, so this workflow cannot ask for `tf-apply`'s token); and keep `ecofolk-deploy`'s roles narrow. It must also
grant `ecofolk-deploy` the custom role in section 8 (ecofolk-infra#173: `firebase.clients.get` and
`firebase.clients.list`), because the web key is read with `firebase apps:sdkconfig`. Then run the negative probes: a non-main ref, another
workflow on main, and this workflow asking for `tf-apply` must each be REFUSED.

**The probe workflow (#256).** `wif-probe.yml` is the "another workflow on main": `gh workflow run wif-probe.yml -R
rosebud785/ecofolk-infra`. It first proves the pool sign-in works, then asks for `ecofolk-deploy` and for `tf-apply`, and
is green only if Google refuses both with `IAM_PERMISSION_DENIED`. A red run is not a refusal until its error says why.
It must pass before the first prod deploy. It probes dev's identities only.

---

## 8. Web config read for the deploy service account (ecofolk-infra#173)

IAM is hand-managed (ecofolk-infra#44), so this is a paste, not Terraform. It belongs in the #165 section B
bootstrap sitting; Andy runs it (via the SME).

**Why.** The deploy reads the web app's public client config (`firebase apps:sdkconfig web`) as the impersonated
`ecofolk-deploy` service account. That SA holds `firebasehosting.admin` and `logging.viewer`, and neither carries
`firebase.clients.get`, so the read is refused and a dev deploy needed the `ECOFOLK_DEPLOY_ENV_OVERRIDE=1` interim.

**Why a custom role, not a predefined one.** The predefined roles that carry `firebase.clients.get` (per Google's
role docs; not measured with `gcloud iam roles describe`, see the PR) bundle it with other Firebase permissions. The custom role `ecofolkDeployWebConfigReader` holds exactly two
permissions: `firebase.clients.get`, and `firebase.clients.list` because `apps:sdkconfig web` runs with no app id, so
the CLI lists the project's apps first (Architect, #182). It is a **separate role from `ecofolkAuthUserManager`** (section 6): that one is the API runtime SA's,
and the deploy SA must not gain user get/update.

**Scope.** One role and one grant per GCP project: dev now; `ecofolk-prod` when prod's deploy SA exists (the deploy
reads the key the same way there).

```bash
PROJECT=<project-id>
DEPLOY_SA=ecofolk-deploy@${PROJECT}.iam.gserviceaccount.com   # the GCP_DEPLOY_SA value

# 1. Create the role (skipped if it already exists).
gcloud iam roles describe ecofolkDeployWebConfigReader --project="$PROJECT" >/dev/null 2>&1 || \
  gcloud iam roles create ecofolkDeployWebConfigReader --project="$PROJECT" \
    --title="EcoFolk deploy web config reader" \
    --permissions=firebase.clients.get,firebase.clients.list --stage=GA

# 2. Grant it to the deploy SA, in the project only.
gcloud projects add-iam-policy-binding "$PROJECT" \
  --member="serviceAccount:${DEPLOY_SA}" \
  --role="projects/${PROJECT}/roles/ecofolkDeployWebConfigReader" --condition=None --format=none
```

**Checks (read the grant, not the plan).**

```bash
gcloud iam roles describe ecofolkDeployWebConfigReader --project="$PROJECT" --format='value(includedPermissions)'
# expect exactly: firebase.clients.get;firebase.clients.list
gcloud projects get-iam-policy "$PROJECT" --flatten='bindings[].members' \
  --filter="bindings.members:serviceAccount:${DEPLOY_SA}" --format='value(bindings.role)'
# expect the custom role listed alongside roles/firebasehosting.admin and roles/logging.viewer, nothing else new
```

**Verify the fix.** `deploy-dev.sh --check` (or the deploy-app workflow's "Resolve web build config" step) passes with
no `VITE_*` exported and no override. Before the grant the same check refuses with "firebase apps:sdkconfig failed".

---

## 9. Narrow the API runtime SA on the media bucket: objectAdmin to objectUser (ecofolk-infra#164)

IAM is hand-managed (ecofolk-infra#44), and `modules/media_bucket` declares no IAM resource by design, so this is a
paste, not Terraform. Andy runs it (via the SME) in the next booked slot, after the ecofolk#1417 freeze lifts.

**Why.** Dev's `ecofolk-api` SA holds `roles/storage.objectAdmin` on `gs://ecofolk-dev-media` (the old L-RUN
wording) alongside `roles/storage.objectUser`. The API only creates, reads, lists and deletes objects
(`packages/api/src/media/gcs-storage.ts`: `save`, `download`, `exists`, `getFiles`, `delete`); it never sets an IAM
policy or ACL. `objectUser` covers all of that and has no object or managed-folder IAM admin. Prod is P15 of the
go-live checklist and gets `objectUser` from day one, so this paste is dev only.

```bash
PROJECT=<dev-project-id>
SA=ecofolk-api@${PROJECT}.iam.gserviceaccount.com
BUCKET=gs://${PROJECT}-media

# 1. Make sure objectUser is held BEFORE objectAdmin goes (it already is in dev; this is idempotent).
gcloud storage buckets add-iam-policy-binding "$BUCKET" \
  --member="serviceAccount:${SA}" --role=roles/storage.objectUser --format=none

# 2. Remove the broader grant.
gcloud storage buckets remove-iam-policy-binding "$BUCKET" \
  --member="serviceAccount:${SA}" --role=roles/storage.objectAdmin --format=none
```

**Check (read the grant, not the plan).**

```bash
# `storage buckets get-iam-policy` rejects --filter (ecofolk-infra#190), so grep the flattened output.
gcloud storage buckets get-iam-policy "$BUCKET" --flatten='bindings[].members' \
  --format='value(bindings.role,bindings.members)' | grep -F "serviceAccount:${SA}"
# expect EXACTLY one line: roles/storage.objectUser, then the SA   (objectAdmin absent)
```

**After it.** A dev upload, a media read and a delete (or the TTL sweep) still succeed as that SA. If any is
refused, re-add `roles/storage.objectAdmin` with the step 1 command and report the denied call on #164.
Out of scope: the export bucket's objectAdmin (P13), which #135 measured as needed.

---

## 10. PR-time plan: the read-only `tf-plan` identity (ecofolk-infra#162)

`infra-plan.yml` lets a reviewer read the REAL dev `terraform plan` of an open PR before it merges (Architect ruling
c7084664707, option B). IAM is hand-managed (ecofolk-infra#44), so the identity is a paste, not Terraform. Andy runs it
(via the SME). **Order: the PR merges first, then this paste, then the first dispatch.** Nothing here runs before merge.

**Run it** (from a session, on this repo's `main`; there is deliberately no `pull_request` trigger):

```bash
gh workflow run infra-plan.yml -R rosebud785/ecofolk-infra -f pr=<open PR number>
```

It posts a **names-only** comment on the PR: each changed resource's address, its actions and the NAMES of the
attributes that change, with destroy and replace called out at the top, and a machine line
`plan-record: <pr-head-sha> <hash>`. No value is posted, sensitive or not (this repo is public).

**What it refuses before it plans** (`scripts/check-plan-tree.sh`, run from `main`'s copy, before `terraform init` and
before auth). It judges the **parse tree**, not the text: every `.tf` and lockfile goes through `hcl2json` (HashiCorp
hcl/v2, the parser Terraform uses), pinned by sha256 in `scripts/fetch-hcl2json.sh` and fetched in CI only, so an
unquoted label (`provider google {`) or a leading `/* … */` cannot hide a construct, and a file that does not parse is a
refusal. Locally the rules are judged on committed JSON (`scripts/tests/hcl/cache/`), and CI proves that JSON is exactly
what the pinned binary emits. The refusals: the PR is not open, is from a fork, or does not target `main`; the tree has a `data "external"` /
`data "http"`, a provider `external` / `http` / `local` / `null`, any resource or data type that does not start with `google_` or `archive_` (an allowlist: the built-in `terraform_remote_state` is refused, wherever the block is nested), any top-level block kind other than `terraform`, `provider`, `variable`, `locals`, `output`, `module`, `resource`, `data`, `moved`, `import` and `removed` (so `check`, `ephemeral` and any future kind are refused by name), a `provisioner`, a module
`source` that is not a local path, a `*.tf.json`, or a provider outside `PLAN_PROVIDER_ALLOWLIST` (in the workflow, on
`main`: today `hashicorp/google`, `hashicorp/google-beta`, `hashicorp/archive`, exactly what the lockfiles hold). Also
refused, because they run at plan time or pick where the credential goes: an `output_path` that is not exactly
`"${path.root}/.terraform/tmp/<file name>"` (the archive data source WRITES a file at plan time); a backend that is not
exactly one `backend "gcs"` with only `prefix = "<literal>"` in `environments/dev`, any `cloud` block, any backend of
another type, any backend in a module; a `*_custom_endpoint` attribute; any symbolic link or committed `.terraform`
directory; a local module whose path leaves the tree; any `.tf` or lockfile that does not parse; and, in a `provider "google"`
or `"google-beta"` block, any attribute or nested block other than `project`, `region`, `zone`, `alias` and
`default_labels` (an allowlist, so a credential, token, impersonation, universe or endpoint change, or anything a
future provider version adds, is refused without anyone naming it). CI runs the same script on this repo's own tree, so
a rule that would refuse today's code fails at review. Such a
PR gets a comment saying there is no PR-time plan and records `plan-record: <sha> static-refused`; the apply's own plan
is then the first one, as before.

**The boundary, and the accepted residual** (Architect design review, infra#162 c7091748530). Static refusal is defence in
depth, not the boundary: the boundary is `tf-plan`'s blast radius, which is why the paste below grants exactly the three
roles and nothing else, why the dev state must hold no secret values (the Deployer confirms, names only), and why the
token lives for the job only. Data reaching Google's APIs (including another project's logs) at `tf-plan`'s privilege is
the accepted residual: no HCL rule can tell our project from one the PR author controls, and the egress is
`googleapis.com` itself. A newly found form that only reaches that residual is a note, not a block.

**The drift rule.** `infra-apply.yml` still re-plans on merge and applies its own saved plan, but a plan WITH changes
applies only if `scripts/check-plan-record.sh` finds, for the merged PR: the merge commit's tree equals the PR head's
tree (use strict "up to date" branch protection, or merge only a PR that is current with `main`), and the latest
`plan-record` for that head has the hash of the apply's own plan (or says `static-refused`). The hash covers each
changed resource's address, its actions and the full list of changed attribute NAMES (never a value), so an apply that
updates different attributes than the reviewer saw does not match. A record counts only as the LAST line of a comment by
`github-actions[bot]` whose FIRST line is one of the two headers `infra-plan.yml` writes.
No record, a different tree or a different hash: the apply REFUSES, applies nothing, and the run goes red. Recovery is a
fresh `infra-plan.yml` dispatch on the PR's head, then a re-run of the apply. While `TF_APPLY_ENABLED` is not `true` the
existing gate already refuses any change; that behaviour is kept.

**Sensitive values in state (#255).** Before each plan, `scripts/check-state-sensitive.sh` reads the dev state through a
pipe and fails the job on any sensitive value that `scripts/state-sensitive-allowlist.txt` does not name. It prints
addresses, attribute paths and environment variable names only. A red run here posts no plan record, so the apply on merge refuses until it is
resolved: take the names to the Architect. Do not add an allowlist line without that ruling.

**Variables.** One new repo variable: `GCP_PLAN_SA` (the `tf-plan` SA email). It reuses `GCP_PROJECT_ID`,
`GCP_WIF_PROVIDER`, `TF_STATE_BUCKET`, `ALERT_CHANNEL_IDS` and the two log-filter variables. Repository-level, because
the plan job names no Environment (a read-only identity bound to a workflow file on `main`).

**The paste (copy it; nothing in it is a value).** Section 7's step "add `attribute.workflow_ref` to the provider's
mapping" must already have run; step 4 below checks it.

```bash
PROJECT=<dev-project-id>
STATE_BUCKET=<tf-state-bucket>          # the repo variable TF_STATE_BUCKET
POOL=<workload-identity-pool-id>        # the pool that GCP_WIF_PROVIDER belongs to
PROVIDER=<workload-identity-provider-id>
REPO=rosebud785/ecofolk-infra
PROJECT_NUMBER="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')"
PLAN_SA="tf-plan@${PROJECT}.iam.gserviceaccount.com"

# 1. The identity: read-only, no key.
gcloud iam service-accounts describe "$PLAN_SA" --project="$PROJECT" >/dev/null 2>&1 || \
  gcloud iam service-accounts create tf-plan --project="$PROJECT" \
    --display-name="Terraform PR-time plan (read-only)"

# 2. Its roles: read the project, read the state (objectViewer on the state bucket ONLY), read Secret Manager METADATA.
#    NEVER roles/secretmanager.secretAccessor.
gcloud projects add-iam-policy-binding "$PROJECT" \
  --member="serviceAccount:${PLAN_SA}" --role=roles/viewer --condition=None --format=none
gcloud projects add-iam-policy-binding "$PROJECT" \
  --member="serviceAccount:${PLAN_SA}" --role=roles/secretmanager.viewer --condition=None --format=none
gcloud storage buckets add-iam-policy-binding "gs://${STATE_BUCKET}" \
  --member="serviceAccount:${PLAN_SA}" --role=roles/storage.objectViewer --format=none

# 3. Trust: ONLY infra-plan.yml at refs/heads/main may impersonate it. The workflow_ref value carries the repository
#    name, so the repository is pinned by the same condition.
gcloud iam service-accounts add-iam-policy-binding "$PLAN_SA" --project="$PROJECT" \
  --role=roles/iam.workloadIdentityUser --format=none \
  --member="principalSet://iam.googleapis.com/projects/${PROJECT_NUMBER}/locations/global/workloadIdentityPools/${POOL}/attribute.workflow_ref/${REPO}/.github/workflows/infra-plan.yml@refs/heads/main"

# 4. The provider must map workflow_ref (section 7), or step 3 trusts nothing.
gcloud iam workload-identity-pools providers describe "$PROVIDER" --workload-identity-pool="$POOL" \
  --location=global --project="$PROJECT" --format='value(attributeMapping)' | tr ',' '\n' | grep -c 'workflow_ref'
# expect 1 or more

# 5. The repo variable.
gh variable set GCP_PLAN_SA --repo "$REPO" --body "$PLAN_SA"
```

**Check (read the grants, not the plan).**

```bash
# roles on the project: expect exactly roles/viewer and roles/secretmanager.viewer
gcloud projects get-iam-policy "$PROJECT" --flatten='bindings[].members' \
  --filter="bindings.members:serviceAccount:${PLAN_SA}" --format='value(bindings.role)'
# on the state bucket: expect exactly one line, roles/storage.objectViewer then the SA
# (`storage buckets get-iam-policy` rejects --filter, ecofolk-infra#190)
gcloud storage buckets get-iam-policy "gs://${STATE_BUCKET}" --flatten='bindings[].members' \
  --format='value(bindings.role,bindings.members)' | grep -F "serviceAccount:${PLAN_SA}"
# who may impersonate it: expect exactly the one principalSet from step 3
gcloud iam service-accounts get-iam-policy "$PLAN_SA" --project="$PROJECT" --format='value(bindings.members)'
# no user-managed keys: expect no output
gcloud iam service-accounts keys list --iam-account="$PLAN_SA" --managed-by=user --project="$PROJECT" --format='value(name)'
```

**Negative probes (each must be REFUSED):** `deploy-app.yml` on `main` asking for `tf-plan`; `infra-plan.yml` on any
ref other than `main` asking for `tf-plan`; `infra-plan.yml` on `main` asking for `tf-apply` (section 7 narrowed
`tf-apply`'s trust to `infra-apply.yml@refs/heads/main`).

**After it.** The first dispatch on a real PR proves the role set. If a read is refused (403), the plan job's log names
the permission: add the narrowest read role that covers it, name it on #162, and re-run. Do not grant anything that
can write, and do not grant `secretAccessor`. Prod is the same mechanism with its own plan SA once `environments/prod`
exists, under ecofolk#400's gates.

---

## 11. Add a registration invite (ecofolk#1500, ecofolk-infra#213)

**If you got "EcoFolk: someone new tried to join"** (ecofolk-infra#225): open Identity Platform › Users and search for
the uid in the email to see the address. To let them in, add it with the steps below; to refuse, do nothing. One email
arrives per person. Several people within 5 minutes may arrive as one email, so also check the newest users.

The `ecofolk-invite` job exists on **dev and prod** (`ecofolk-dev`, `ecofolk-prod`), and each project has its own invite
list: choose the project in the console before you run it. Run by a **GCP Administrator** (today: Andy, project owner).
Not through GitHub, a SQL console or database admin rights. An address never goes in an issue, a PR, a committed file
or this runbook. Each subsection below says which projects it applies to.

### 11.0 The `ecofolk-invite` job (ecofolk#1416, ecofolk-infra#218)

**Applies to dev and prod.** Guest invitations were added on prod on 2026-12-21 (ecofolk#1508).

Needs the `ecofolk-invite` job on the deployed image: each app deploy to a project updates that project's job and never
runs it. If the job does not exist yet, or a deploy has not run since it was created: on **dev**, use the fallback below;
on **prod**, stop and ask the Deployer. The fallback commands name `ecofolk-dev`, so they would add the person to dev's
list.

Console › Cloud Run › Jobs › **`ecofolk-invite`** › **Execute with overrides** › Variables & secrets:

1. `ADDRESSES` = the list, pasted as is. Commas, semicolons, spaces and newlines all separate. At most 500.
2. `TAG` = who or why, 1 to 200 characters. Required whenever `ADDRESSES` is set.
3. **Execute**, then read the execution's **Logs**.

With **no `ADDRESSES`**, the job prints the active-users report, then the invite count (ecofolk#1927): choose
**Execute** (no overrides), then open the execution's **Logs**. It changes nothing. There are no positional arguments and
nothing to delete first, so the `migrate.js` trap below cannot happen here.

A project prints the report only once its deployed release includes ecofolk#1928 (`30488ce0`); an older one prints just
the count. On 2026-12-21 dev had it and prod (`10696130`) did not.

**Reading the report.** The first lines are totals: how many accounts there are (not counting QA accounts), how many of them have signed in ever, was active today (since midnight Central) and
in the last 7 and 30 days; invites never used; people who tried to join without one; and how many QA accounts are left
out. Then one numbered line per person, most recently active first:
`001 Human7 a***@domain joined <date time> last active <date time>`, with `suspended` if so. Times are Central. At most
500 people are listed; the totals cover everyone. To tell two look-alike addresses apart, match the joined time in
Identity Platform › Users. "Active" means a signed-in request (reading signed out is not counted), and only each
person's latest is kept. The last line is `total N used N unused N`. If `failed (<code>)` appears with no report lines
above it, the report failed; if it comes after the report, only the final count failed.

**This repo is public: never paste the report's output into an issue, PR or file here.**

**Use Execute with overrides, never "Edit" the job.** An edit saves the list into the job's configuration. Terraform
would revert it on the next apply, but by then it has been stored.

**Reading the log.** Each item prints `added a***@domain` or `already invited a***@domain`. A bad item prints
`rejected item N: not an email address`, and a database error prints `failed item N (<code>)`; N is the item's 1-based
position in your list, never its value. Then two summary lines:
`added N already N rejected N failed N duplicates N ignored N` and `total N used N unused N`. `ignored` counts
items with no `@` and no `.`, such as the name words of a pasted "To:" line (`Ada Lovelace <ada@example.org>`): they are
skipped, not rejected, and do not fail the run. A word with a dot but no `@` is a broken address and is rejected. The execution shows **Failed**
(exit 1) if any item was rejected or failed, even though the good items were added; re-running the same list is the
recovery, since every add is idempotent. The addresses stay in the execution's override record in the private GCP
project (accepted under ecofolk#1496).

### Fallback: the CLI on `ecofolk-migrate`

**Written for dev:** the commands below name `ecofolk-dev`. They are not written or recorded as used for adding an
invitation on prod.

**Use Cloud Shell, not the console's override form.** `--args` replaces the job's arguments outright. The console form
keeps the job's own `migrate.js` argument unless you delete it, and the job then runs a migration, succeeds, and adds
nothing.

1. **Add.** In Cloud Shell, one command, on one line. Always pass `--project` and `--region`; without `--region`, gcloud
   stops at a region prompt, and the next paste lands in it.

   ```bash
   gcloud run jobs execute ecofolk-migrate --project=ecofolk-dev --region=northamerica-northeast1 --wait --args=/app/packages/db/dist/cli/invite.js,add,<address>,--by,<tag>
   ```

   `<tag>` says who or why: 1 to 200 characters, with **no commas or spaces** (commas split `--args`).

   The count in steps 2 and 3 is the proof of an add. If you also want the add's own log line, read that execution's
   log by name, putting its name in place of `EXECUTION_NAME`:

   ```bash
   gcloud logging read "resource.type=cloud_run_job AND resource.labels.job_name=ecofolk-migrate AND labels.\"run.googleapis.com/execution_name\"=EXECUTION_NAME" --project=ecofolk-dev --freshness=1h --format="value(textPayload)"
   ```

   It reads `added a***@domain` or `already invited a***@domain`; both count as success. A pasted execution name goes
   stale fast: check it is the one from this add, not an earlier one.

2. **Check.** Count, then print the latest count line with its timestamp (one paste):

   ```bash
   gcloud run jobs execute ecofolk-migrate --project=ecofolk-dev --region=northamerica-northeast1 --wait --args=/app/packages/db/dist/cli/invite.js,count && gcloud logging read "resource.type=cloud_run_job AND resource.labels.job_name=ecofolk-migrate AND textPayload:\"total \"" --project=ecofolk-dev --freshness=10m --limit=1 --format="value(timestamp,textPayload)"
   ```

3. **Read the result.** The line is `total N used N unused N`. Check that its timestamp is from this run; if it is
   older, the new line is not in the log yet, so repeat the `gcloud logging read` half. **The count, not the execution's
   success, is the proof:** `unused` must go up by one per new address, so run step 2 before step 1 as well to have the
   starting number.

**Console fallback** (Cloud Run › Jobs › `ecofolk-migrate` › Execute with overrides): under Container arguments,
**delete the existing `/app/packages/db/dist/cli/migrate.js` entry first**, then enter
`/app/packages/db/dist/cli/invite.js`, `add`, `<address>`, `--by`, `<tag>` as five separate arguments. Then do steps 2
and 3 above.

The address stays in the execution's override record in the private GCP project, and in Cloud Shell's history in the
Administrator's own home directory. Both are accepted under ecofolk#1496.

**Performed 2026-12-07** (ecofolk#1500 c7499716204): count went from `total 1 used 1 unused 0` to
`total 2 used 1 unused 1`.

### 11.1 Grant or revoke a capability (ecofolk#1547, ecofolk#1618)

**Where this may be used.** Dev, and on prod only for the grant described here. **Andy ruled on 2026-12-14
(ecofolk#1416 c7704618792): the project owner's own account, and nobody else's, is moderator and admin for the launch.**
Any other use on prod needs a new ruling.

**The prod grant** (ecofolk#1416 c7704748116) is one paste, which the Deployer writes and the owner runs in their own
Cloud Shell, right after their first prod sign-in (planned for 2026-12-16). Nothing to type. **Nobody else may sign in
to prod until the paste has ended in `MODERATOR DONE`**, including any second account of the owner's: with two people
there it stops and changes nothing. It runs with `ecofolk-prod` as the project:

1. Count invitations (`invite.js,count`). Carry on only if exactly one has been used. None means the owner has not
   signed in yet; the same paste can be run again later.
2. `list` (step 1 below). Carry on only if it shows exactly one person, and use the number it shows.
3. Grant `moderator`, `reviewer`, then `editor` to that number. `already <cap>` counts as success, so it is safe to run
   twice. The account's own tellings then publish without waiting for review.
4. `list` again. All three must show.

The paste reads each result from that run's own log, by execution name. It waits up to about three minutes for each log
and believes it only when two reads in a row match; if no line arrives it stops, and silence is never success. Use
`--args` on the execution only and never change the job, whose normal arguments run the migrations.

**Admin needs no grant:** the owner already owns the Google Cloud project, and the app's admin pages are off on prod.

**Performed on prod:** by 2026-12-17 the owner's main account held all three roles (ecofolk#1416 c7810954295). The
"nobody else may sign in" rule above was only for running this paste, and no longer applies to it. **This does not clear
guests to sign in to prod:** that waits until the owner says so (ecofolk#1508 c7923298948). The paste stops when prod has
more than one person, so it is not for running again.

Needs the image with ecofolk#1619 deployed to the project you run it in (the Deployer
confirms); before that, only `moderator` works. `<cap>` is `editor`, `reviewer` or `moderator`, the three capabilities;
`content_admin` and `system_admin` are roles, not capabilities, and are refused (exit 2, nothing written). Users are
named by Human number; no address or name is entered or printed. Run in Cloud Shell, each command on one line, in this
order, with the capability in place of `<cap>` and the number in place of `<N>`.

1. **List**, and confirm each number you are about to change is the expected account.

   ```bash
   gcloud run jobs execute ecofolk-migrate --project=ecofolk-dev --region=northamerica-northeast1 --wait --args=/app/packages/db/dist/cli/capability.js,list
   ```

2. **Grant and/or revoke.** Run only what you need. For a hand-over, **grant first, then revoke**, so there is a
   holder of the capability whatever the revoke says. There is no database pre-read: a refused revoke writes nothing.

   ```bash
   gcloud run jobs execute ecofolk-migrate --project=ecofolk-dev --region=northamerica-northeast1 --wait --args=/app/packages/db/dist/cli/capability.js,grant,<cap>,--human,<N>
   ```

   ```bash
   gcloud run jobs execute ecofolk-migrate --project=ecofolk-dev --region=northamerica-northeast1 --wait --args=/app/packages/db/dist/cli/capability.js,revoke,<cap>,--human,<N>
   ```

3. **List** again (step 1's command).

Each result is in that execution's log (put its name in place of `EXECUTION_NAME`):

```bash
gcloud logging read "resource.type=cloud_run_job AND resource.labels.job_name=ecofolk-migrate AND labels.\"run.googleapis.com/execution_name\"=EXECUTION_NAME" --project=ecofolk-dev --freshness=1h --format="value(textPayload)"
```

A change reads `Human<N>: <cap> granted` or `Human<N>: <cap> revoked`; `already <cap>` and `not a <cap>` (`not an
editor`) mean nothing changed. Each change also writes one audit row (`account_actions`, action = the capability, no
actor). Revoke refuses a user whose capability comes from the legacy role or flag, and says which
(`Human<N>'s <cap> comes from its legacy role (<role>); not changed`, or `... legacy flag; not changed`, exit 1). A bad
`<cap>` or number is a usage error (exit 2), and `no such human: Human<N>` means the number is wrong.

**If a revoke is refused,** that user still holds the capability (`list` cannot predict this). Tell the Architect. Per
the ruling on ecofolk#1547 (c7530809964):

- **Legacy flag** (`is_moderator`, role not `content_admin`): a `--legacy` option on revoke is built as a follow-up. It
  does not exist yet.
- **A legacy role** (`editor`, `content_admin`): no CLI change. Removing it changes the role, and for `content_admin`
  also removes editor, reviewer and moderator, so it goes to Andy through the SME.

---

## 12. Applying prod Terraform (ecofolk-infra#284)

This records the route already in use for prod (infra#219, ecofolk#1941). It adds no new procedure.

**Who.** Andy only, with his own credentials. Agents write and QA the paste, and the Deployer verifies
the read-back afterwards. There is no `tf-apply` service account on prod.

**From where.** Cloud Shell. CI never plans or applies `environments/prod`: it only validates it
(`scripts/check-workflows.sh` rule 5, ecofolk-infra#88, pipeline design §6.2), and `infra-apply.yml`
says "This workflow never touches environments/prod."

**How.**

1. Andy runs the paste in Cloud Shell. It runs `terraform plan -out=<planfile>` and prints the plan
   summary (adds, changes, destroys) first.
2. The plan output goes to the SME. The Deployer checks it against the changes the paste allows and
   gives GO. The paste itself also refuses, before the APPLY prompt, if the plan holds anything outside
   that scope. On a STOP, nothing is re-run: the output goes back through the SME.
3. Only after the Deployer's GO, Andy types `APPLY`. The paste then applies **that saved plan file**,
   never a bare `apply`.
4. The read-back is posted on the issue, and the Deployer verifies it.

**Why.** From the Architect's ruling on infra#219 (P3, §1, 2026-12-08,
[comment](https://github.com/rosebud785/ecofolk-infra/issues/219#issuecomment-7523317121)):

- CI never applies prod, so every prod apply is an attended sitting anyway. A standing identity holding
  `editor` plus IAM-admin and Secret Manager admin "would only add attack surface: a key or an
  impersonation path that exists between sittings for no reason."
- Andy is already the project owner, so this route needs no grant.
- The saved-plan guardrail is the same discipline as dev's plan record, done by hand.

**Revisit when** prod applies have to run unattended, or become frequent. A narrow, impersonation-only
identity gets designed then, not copied from dev.

---

## 13. The `ecofolk-prod` spend cap: what it is, what happens at the limit, how to lift or change it (ecofolk#1839)

This records a console setting, not a Terraform resource: Andy created it by hand in the Google Cloud console on
2026-12-17, after the billing upgrade (ecofolk#1822). Nothing in `environments/prod` creates or manages it, so a
Terraform apply neither adds nor removes it. Nothing here was read from Google Cloud. The facts are from the record on
ecofolk#1839, the Architect's limits on ecofolk#1822, and the Deployer's reading of Google's public documentation
([Manage spend cap budgets](https://docs.cloud.google.com/billing/docs/how-to/budgets-spend-caps) and the "Budget spend
caps" section of [Cloud Run billing settings](https://docs.cloud.google.com/run/docs/configuring/billing-settings)),
posted on ecofolk-infra#297. Only a live look at the console can confirm the page shows these exact labels today; that
is Andy's to do, so it is marked below where it matters.

### 13.1 What it is

| | |
| - | - |
| **Name** | `ecofolk-prod Cloud Run cap` |
| **Type** | Spend cap enforcement (a budget that acts, not only warns) |
| **Scope** | project `ecofolk-prod`, service Cloud Run only (the API server) |
| **Amount** | **$35** a month |
| **What it counts** | gross estimated cost, **before credits**. The remaining free-trial credit does not hold the cap off: $35 of gross Cloud Run cost stops the site even while credit pays the bill |
| **Resets** | the first of each month (the first reset after setting it is 2027-01-01) |
| **Warning emails** | at 50%, 80% and 100% of the cap: $17.50, $28 and $35 |

It is the only limit on production's server cost until the Architect's own switch for everything in production
(ecofolk-infra#270) is in place. A normal month for production is about $12 in total.

### 13.2 What happens when it is hit

- **Google stops the live site's server** (the Cloud Run API) once its cost in the month passes $35. While it is paused,
  Google's documentation says any existing service "will fail to serve traffic and return 5xx errors."
- **Nothing is deleted, and billing is never cut.** The database and the stored photos stay as they are, and they keep
  costing money for the rest of the month (the Architect allowed up to about $12).
- **Google's cost figures run late,** by up to about a day, so the stop can come after $35 has been passed.
- **It comes back by itself.** On the first of the month an enforced cap is lifted automatically and paused services
  resume. After a manual lift (13.3), services "might take up to one hour to fully return to normal function": allow up
  to an hour before treating a 5xx as a new fault. Neither page asks for a redeploy or a traffic change. That nothing at
  all is needed from us is the Deployer's inference from the documentation, not a quoted statement; the first real stop
  or a rehearsal (never forced in prod) is what proves it.

### 13.3 How Andy lifts or changes it

Only Andy can do this: the budget sits on the billing account he owns. It is done in the browser, with the SME, not from
a terminal.

**While the cap is enforced (the site is stopped), you can neither edit nor delete it.** Google's documentation says
"You can't edit the settings of a spend cap budget while it's enforced" and "You can't delete a spend cap budget while
it's enforced." The way out is a separate action:

1. Open the Google Cloud console, **Billing**, then **Budgets & alerts**. While a cap is enforced, the page shows a
   spend-caps banner. Click the budget's name, `ecofolk-prod Cloud Run cap`, which opens the **Edit budget** page.
2. Select **Lift spend cap**, then **Confirm**. The status becomes *Lifted* and paused services restart (allow up to an
   hour, see 13.2).
3. After a lift, the cap "won't trigger again for the rest of the budget period, unless you edit the budget to increase
   the target amount." So **without a raise, production has no cap until the first of the next month.** To keep a cap for
   the rest of the month, edit the budget now and set a higher monthly amount, then save.
4. Check the budget in the list shows the status and amount you meant. If the page won't allow the change, stop and tell
   the SME.
5. Tell the Deployer, who checks the API is serving again.
6. Record the change, and the reason, on ecofolk#1839 or a new issue, so the next reader knows why the figure moved.

**To change the amount when the site is not stopped,** open the same budget and edit the amount: an ordinary edit.
**Do not delete the budget.** Deleted budgets "can't be recovered", the documentation gives deleting no unpause effect,
and it would remove the only limit on production's server cost.

**Lifting needs a specific permission** on the billing account (`billing.budgets.configureSpendCap`) or on the project
(`billing.resourcebudgets.configureSpendCap`). Andy, as billing admin, should have it, but whether he does is a live
read of the console that only he can make. **Still to confirm by Andy, live:** that the page shows these labels and
that he can use **Lift spend cap**. Google's Cloud Run documentation also says the cap can be "adjusted or lifted" from
the Cloud Run console's overview page, with no click path given; this runbook uses the Billing path.

**Do not** raise or lift it to get past a bill you do not understand. A stop at $35 in a month that normally costs about
$12 means something is wrong, and the stop is the point of the cap: find out why first.

### 13.4 Where the budgets are written down

The cap is one of the owner's budgets, kept in his budget register (entries B8, the trial credit, and B9, the
account-wide budget). The billing upgrade was done on 2026-12-17, just before the cap was created, and the trial credit
still shows on the Credits page afterwards. Keep that register in step with this section when the cap changes.

## 14. The spending stop switch: what it stops, what Andy sees, and how to restart (ecofolk-infra#270)

**Draft. The switch is not armed in production, and the dev test has not proved it yet.** Everything here comes from the
Architect's build spec on ecofolk#1822 (2026-12-31). Anything marked **TO BE CONFIRMED** waits for the dev test or for
the restart paste to be written. If the dev test hasn't fully passed by Tue 2027-01-05 12:00 CT, production is not armed,
and the only limit on the server is the spend cap in section 13.

**While the switch has stopped production, nobody deploys or applies.** What a deploy or a Terraform apply does to a
stopped service has not been tested.

### 14.1 What it stops, and what it doesn't

It is our own switch for production, separate from Google's spend cap (section 13). A budget's message starts it, and it
acts when this month's cost (US Pacific time) reaches the set share of that budget. A forecast alone never stops
anything.

| It stops | It does **not** stop |
| - | - |
| The API server: set to zero copies, so the app can't be used | **Billing.** It is never cut |
| Every scheduled job that is running, except the nightly database export, which keeps running so backups continue | **The database**, which keeps running and keeps costing |
| | **Stored files**, which stay and keep costing |
| | **The website.** The page can still be downloaded, and that keeps costing |

Nothing is deleted. Google's cost figures arrive late, so the stop is not exact and more can be spent after it.

### 14.2 The warning emails

Andy gets budget emails as this month's cost rises, before and at the point where the switch acts. The amounts are kept
on ecofolk#1822, not in this public repository.

### 14.3 What Andy sees when it trips

- An alert on the existing alert channels. There is also one if a run of the switch fails.
- The app stops working: the server refuses requests.
- The alert lists what was stopped, which jobs were paused and anything that failed: **TO BE CONFIRMED** (the spec puts
  that list in the run's result, and the restart uses it).
- The exact wording of the alert, and what the page shows: **TO BE CONFIRMED.**

If an action failed, the switch still tries the others, so production may be only partly stopped.

### 14.4 How to restart

The switch is not expected to undo itself, on the first of the month or otherwise (**TO BE CONFIRMED**). Find out why the
cost was reached before restarting.

1. **Raise the budget first.** In the Google Cloud console, **Billing**, then **Budgets & alerts**, edit the budget
   `ecofolk-prod-spend-stop`. The new amount must be high enough that this month's cost is below the stop share of it.
   Without this, Google's next message stops the app again.
2. **Then run the restart paste.** It starts the server again and resumes exactly the jobs the switch paused.
   A late message still carrying the old budget can stop the app once more. If that happens, run the restart paste
   again.
   - Where the paste is kept: **TO BE CONFIRMED** (it has to be reachable from a phone).
   - How long the restart takes: **TO BE CONFIRMED** (to be timed on dev).
3. Check that the app works and that the same server version answers. Tell the Deployer.
4. The restart does not lift Google's spend cap. If that stopped the server too, lift it as in 13.3.
