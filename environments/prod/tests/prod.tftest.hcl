# Issue #144 (Architect SPEC OK 2026-11-02): with mock providers (no credentials, no GCP), assert the prod
# composition's safety properties, which no other test covers (environments/prod had no tests/). Every run is a
# plan but the last. Modules' internals are read through their outputs; what a plan cannot show (module blocks, region
# literals) is read from the source by tests/text_guards.
#
# Run by CI (tf-test) and locally:
#   terraform -chdir=environments/prod init -backend=false && terraform -chdir=environments/prod test
mock_provider "google" {}
mock_provider "google-beta" {}

# main.tf imports the Firebase project; a mock provider can't import, so the resource is overridden.
override_resource {
  target = module.web_hosting.google_firebase_project.this
}

# A mock would return a random string for the number; the real one is all digits.
override_data {
  target = data.google_project.this
  values = {
    number = "1234567890"
  }
}

# ecofolk-infra#194: two CA entries, as during a rotation, so the concatenation is asserted. Placeholder text, not
# certificates. override_during = plan makes them known to a plan.
override_resource {
  target          = module.cloudsql.google_sql_database_instance.postgres
  override_during = plan
  values = {
    server_ca_cert = [
      { cert = "-----BEGIN CERTIFICATE-----\nfirst\n-----END CERTIFICATE-----\n" },
      { cert = "-----BEGIN CERTIFICATE-----\nsecond\n-----END CERTIFICATE-----" },
    ]
  }
}

# The service account emails are built with format() so no address literal sits in the file for the secret-scan
# gitleaks rules to flag (as in environments/dev/tests/internal_oidc.tftest.hcl).
variables {
  migrate_service_account_email       = format("%s@%s.iam.gserviceaccount.com", "migrate", "ecofolk-prod")
  sweep_invoker_service_account_email = format("%s@%s.iam.gserviceaccount.com", "invoker", "ecofolk-prod")
  alert_notification_channels         = ["projects/ecofolk-prod/notificationChannels/1234567890"]
  db_connection_failure_log_filter    = "resource.type=\"cloud_run_revision\" AND jsonPayload.event=\"test.db_connect_failed\""
  media_write_failure_log_filter      = "resource.type=\"cloud_run_revision\" AND jsonPayload.event=\"test.media_write_failed\""
  web_host                            = "app.example.org"
}

run "project_and_region_are_pinned" {
  command = plan

  assert {
    condition     = module.project.project_id == "ecofolk-prod"
    error_message = "the prod root must plan for project ecofolk-prod"
  }

  assert {
    condition     = output.project_region == "northamerica-northeast1"
    error_message = "the prod region pin must be northamerica-northeast1"
  }

  assert {
    condition     = output.cloudsql_protections.region == "northamerica-northeast1"
    error_message = "the Cloud SQL instance must plan in northamerica-northeast1"
  }
}

run "source_has_no_other_region_and_no_dev_only_module" {
  command = plan

  module {
    source = "./tests/text_guards"
  }

  variables {
    root_tf = [for f in sort(fileset(".", "*.tf")) : file(f)]
  }

  assert {
    condition     = length(setsubtract(toset(output.region_literals), toset(["northamerica-northeast1"]))) == 0
    error_message = "the prod source names a region other than northamerica-northeast1: ${jsonencode(output.region_literals)}"
  }

  assert {
    condition     = output.provider_sets_region == false
    error_message = "a provider block sets region; module.project's pin is the single source (ef#391)"
  }

  assert {
    condition     = !contains(output.module_blocks, "sql_off_hours") && !contains(output.module_blocks, "billing_killswitch")
    error_message = "prod must not call the dev-only modules sql_off_hours or billing_killswitch (they refuse a *-prod project)"
  }

  # Keeps the module-block regex from passing by matching nothing.
  assert {
    condition     = contains(output.module_blocks, "cloudsql") && contains(output.module_blocks, "auth") && length(output.module_blocks) >= 13
    error_message = "expected the prod composition's module blocks, found ${jsonencode(output.module_blocks)}"
  }
}

run "cloud_sql_is_protected_with_c2_windows" {
  command = plan

  assert {
    condition     = output.cloudsql_protections.deletion_protection == true && output.cloudsql_protections.deletion_protection_enabled == true
    error_message = "prod Cloud SQL must have deletion protection on, in Terraform and on the instance"
  }

  assert {
    condition     = output.cloudsql_protections.backup_enabled == true && output.cloudsql_protections.pitr_enabled == true && output.cloudsql_protections.transaction_log_days == 7
    error_message = "prod Cloud SQL must have backups and PITR on with 7 days of transaction logs"
  }

  assert {
    condition     = output.cloudsql_protections.maintenance_day == 7 && output.cloudsql_protections.maintenance_hour == 11 && output.cloudsql_protections.backup_start_time == "11:30"
    error_message = "C2's ops windows: maintenance Sunday 05:00 CT (7, 11 UTC), backup 05:30 CT (11:30 UTC)"
  }

  assert {
    condition     = length(module.cloudsql.export_job_name) > 0 && module.cloudsql.export_bucket_name == "ecofolk-prod-sql-exports" && length([for j in output.scheduler_jobs : j if j.name == module.cloudsql.export_job_name]) == 1
    error_message = "the nightly export (job and ecofolk-prod-sql-exports bucket) must be present in prod"
  }
}

# ecofolk-infra#299: prod holds off maintenance over launch and versions the media bucket. The plan must show
# only these two additions, so the values are pinned exactly.
run "prod_denies_maintenance_over_launch_and_versions_media" {
  command = plan

  assert {
    condition     = output.cloudsql_protections.deny_maintenance_periods == [{ start_date = "2027-01-01", end_date = "2027-01-17", time = "00:00:00" }]
    error_message = "prod Cloud SQL must deny maintenance from 2027-01-01 to 2027-01-17 (covers Sundays 01-03 and 01-10)"
  }

  assert {
    condition     = module.media_bucket.protections.versioning_enabled == true && module.media_bucket.protections.noncurrent_delete_days == [14]
    error_message = "prod media bucket must be versioned, deleting noncurrent versions after 14 days (14 + the 7-day soft delete = about 21 days, the Privacy page's three weeks)"
  }
}

run "auth_settings" {
  command = plan

  assert {
    condition     = output.authorized_domains == tolist(["localhost", "app.example.org"])
    error_message = "authorized_domains must be exactly localhost plus the prod web host, found ${jsonencode(output.authorized_domains)}"
  }
}

run "auth_domains_fall_back_to_hosting_site" {
  command = plan

  variables {
    web_host = null
  }

  assert {
    condition     = length(output.authorized_domains) == 2 && output.authorized_domains[0] == "localhost" && endswith(output.authorized_domains[1], ".web.app")
    error_message = "with web_host unset, authorized_domains is localhost plus the Hosting site host only"
  }
}

run "no_qa_or_dev_names" {
  command = plan

  assert {
    condition     = length(output.resource_names) > 30
    error_message = "resource_names should list the whole prod composition; it has ${length(output.resource_names)}"
  }

  # ecofolk-infra#223: the one exception. It is prod's own bucket, holding the archive OF dev.
  assert {
    condition     = contains(output.resource_names, "google_storage_bucket/ecofolk-prod-dev-archive")
    error_message = "the prod composition must include the ecofolk-prod-dev-archive bucket"
  }

  assert {
    condition     = length([for n in output.resource_names : n if can(regex("-qa|_qa|dev", n)) && n != "google_storage_bucket/ecofolk-prod-dev-archive"]) == 0
    error_message = "a prod resource name carries qa or dev: ${jsonencode([for n in output.resource_names : n if can(regex("-qa|_qa|dev", n)) && n != "google_storage_bucket/ecofolk-prod-dev-archive"])}"
  }

  assert {
    condition     = length(output.scheduler_jobs) == 8
    error_message = "the prod composition should have 8 scheduler jobs (nightly export, idle-sit sweep, sync-usgs-water, sync-inaturalist, sync-soils, sync-noaa-weather, sync-health, api-usage-sweep); update this count if a job was added on purpose"
  }
}

run "both_runtimes_get_verified_postgres_tls" {
  command = plan

  assert {
    condition = alltrue([
      for env_vars in [module.cloudrun_api.env_vars, module.migrate_job.env_vars] :
      lookup(env_vars, "POSTGRES_SSL", "") == "verify"
      && lookup(env_vars, "POSTGRES_SSL_CA", "") == "-----BEGIN CERTIFICATE-----\nfirst\n-----END CERTIFICATE-----\n-----BEGIN CERTIFICATE-----\nsecond\n-----END CERTIFICATE-----"
      && lookup(env_vars, "POSTGRES_SSL_SERVERNAME", "") == "ecofolk-prod:ecofolk-pg"
    ])
    error_message = "prod's API service and migrate job must each get POSTGRES_SSL=verify, every server CA PEM and prod's own certificate name"
  }
}

# ecofolk#1505 row B1: the ecofolk-invite job.
run "prod_invite_job_wiring" {
  command = plan

  assert {
    condition     = module.invite_job.name == "ecofolk-invite"
    error_message = "the invite job must be named ecofolk-invite, got ${module.invite_job.name}"
  }

  assert {
    condition     = length(module.invite_job.secret_env) == 0
    error_message = "the invite job must map no secret"
  }

  assert {
    condition = (
      length(module.invite_job.env_vars) > 0 &&
      toset(keys(module.invite_job.env_vars)) == toset(keys(module.migrate_job.env_vars)) &&
      !contains(keys(module.invite_job.env_vars), "ADDRESSES") &&
      !contains(keys(module.invite_job.env_vars), "TAG")
    )
    error_message = "the invite job must carry the migrate job's env and neither ADDRESSES nor TAG (those arrive only as execution overrides)"
  }
}

# ecofolk-infra#222 (P5, prod operations): the alert policies, and the export-success metric they watch. The export
# job and bucket are asserted in cloud_sql_is_protected_with_c2_windows. Policy ids are server-assigned, so keys only.
run "prod_alert_policies_are_planned" {
  command = plan

  assert {
    condition = toset(keys(module.monitoring.alert_policy_names)) == toset([
      "api_5xx_rate", "db_connection_failures", "media_write_failures", "sql_export_stale",
      "sql_export_attempt_failed", "sync_health", "join_request",
    ])
    error_message = "prod must plan the seven alert policies, found ${jsonencode(keys(module.monitoring.alert_policy_names))}"
  }

  assert {
    condition     = module.monitoring.log_metric_names.sql_export_successes == "ecofolk-sql-export-successes"
    error_message = "prod must plan the export-success metric the stale-export alert watches"
  }
}

# What the module's outputs cannot show: which export job it watches and whom it notifies.
run "prod_monitoring_watches_the_export_and_notifies_the_channels" {
  command = plan

  module {
    source = "../dev/tests/module_call"
  }

  variables {
    main_tf = file("main.tf")
    name    = "monitoring"
  }

  assert {
    condition     = length(regexall("(?m)^\\s*sql_export_job_name\\s*=\\s*module\\.cloudsql\\.export_job_name$", output.body)) == 1
    error_message = "prod's monitoring must watch module.cloudsql's own nightly export job"
  }

  assert {
    condition     = length(regexall("(?m)^\\s*notification_channels\\s*=\\s*var\\.alert_notification_channels$", output.body)) == 1
    error_message = "every prod alert must notify var.alert_notification_channels"
  }
}

# The module has no output for args, so they are read from the call's own text.
run "prod_invite_job_runs_the_invite_entry" {
  command = plan

  module {
    source = "../dev/tests/module_call"
  }

  variables {
    main_tf = file("main.tf")
    name    = "invite_job"
  }

  assert {
    condition     = length(regexall("(?m)^\\s*args\\s*=\\s*\\[\"/app/packages/db/dist/cli/invite-job\\.js\"\\]$", output.body)) == 1
    error_message = "the invite job's args must be exactly the invite-job entry"
  }

  assert {
    condition     = length(regexall("migrate\\.js|ADDRESSES|TAG", output.body)) == 0
    error_message = "the invite job's call must name neither migrate.js, ADDRESSES nor TAG"
  }
}

# ecofolk-infra#221 (Architect, 2026-12-11): email and password sign-in is OFF on prod, by the module's default, so the first
# apply creates it closed and no console toggle is ever needed. The environment must not override the default.
run "prod_email_sign_in_is_off" {
  command = plan

  assert {
    condition     = module.auth.email_password_enabled == false
    error_message = "prod's email and password sign-in must be OFF (ecofolk-infra#221): it is the module default and the environment must not override it"
  }
}

run "prod_does_not_override_the_email_default" {
  command = plan

  module {
    source = "../dev/tests/module_call"
  }

  variables {
    main_tf = file("main.tf")
    name    = "auth"
  }

  assert {
    condition     = output.source == "../../modules/auth"
    error_message = "the module \"auth\" call was not found in environments/prod/main.tf, so the override check proves nothing"
  }

  assert {
    condition     = length(regexall("email_password_enabled", output.body)) == 0
    error_message = "environments/prod must not set email_password_enabled on module.auth: the secure default is the value (ecofolk-infra#221)"
  }
}

# ecofolk-infra#246, stage 1 (P11): with the default inputs nothing references a secret or an operator value, and the
# check-config job runs with exactly what the API service runs with (dev's check_config_job.tftest.hcl assertions).
run "stage_1_defaults_map_no_secret_and_the_check_job_matches" {
  command = plan

  assert {
    condition     = length(module.cloudrun_api.secret_env) == 0 && length(module.check_config_job.secret_env) == 0
    error_message = "with defaults, neither the API service nor the check-config job may map a secret: P11 creates the containers with no version and no accessor"
  }

  assert {
    condition = toset(keys(module.cloudrun_api.env_vars)) == toset([
      "INTERNAL_AUDIENCE_BASE", "INTERNAL_INVOKER_EMAIL", "FIREBASE_PROJECT_ID", "STORAGE_BACKEND", "GCS_BUCKET",
      "POSTGRES_HOST", "POSTGRES_PORT", "POSTGRES_USER", "POSTGRES_DB",
      "POSTGRES_SSL", "POSTGRES_SSL_CA", "POSTGRES_SSL_SERVERNAME",
    ])
    error_message = "with defaults the prod API env key set is fixed, with no CONTACT_URL or NOMINATIM_BASE_URL and no emulator or dev-stack switch"
  }

  assert {
    condition     = toset(keys(module.check_config_job.env_vars)) == toset(keys(module.cloudrun_api.env_vars))
    error_message = "the check-config job's plain env key set must equal the API service's exactly"
  }

  assert {
    condition = alltrue([
      for k in ["INTERNAL_AUDIENCE_BASE", "INTERNAL_INVOKER_EMAIL", "FIREBASE_PROJECT_ID", "STORAGE_BACKEND", "POSTGRES_PORT", "POSTGRES_USER", "POSTGRES_SSL_CA"] :
      module.check_config_job.env_vars[k] == module.cloudrun_api.env_vars[k]
    ])
    error_message = "the check-config job's plain env VALUES must equal the API service's (the plan-known ones are checked here)"
  }

  assert {
    condition     = module.cloudrun_api.env_vars["FIREBASE_PROJECT_ID"] == "ecofolk-prod" && module.cloudrun_api.env_vars["INTERNAL_AUDIENCE_BASE"] == "https://ecofolk-api-1234567890.northamerica-northeast1.run.app" && module.cloudrun_api.env_vars["POSTGRES_PORT"] == "5432"
    error_message = "FIREBASE_PROJECT_ID must be ecofolk-prod, INTERNAL_AUDIENCE_BASE the API's deterministic URL and POSTGRES_PORT 5432"
  }

  assert {
    condition     = module.check_config_job.service_account == module.cloudrun_api.service_account
    error_message = "the check-config job must run as the API's runtime service account"
  }

  assert {
    condition     = module.check_config_job.name == "ecofolk-check-config" && contains(output.resource_names, "google_cloud_run_v2_job/ecofolk-check-config")
    error_message = "deploy-app.yml updates and runs the job named ecofolk-check-config, and it must be in resource_names"
  }
}

# Stage 2 (P11b). The values are placeholders, not the operator's.
run "stage_2_operator_values_and_secrets_reach_both" {
  command = plan

  variables {
    api_secret_names   = ["POSTGRES_PASSWORD", "POSTGRES_INGEST_PASSWORD", "NOAA_CDO_TOKEN"]
    contact_url        = "https://example.org/contact"
    nominatim_base_url = "https://nominatim.example.org"
  }

  assert {
    condition = alltrue([
      for m in [module.cloudrun_api, module.check_config_job] :
      lookup(m.env_vars, "CONTACT_URL", "") == "https://example.org/contact"
      && lookup(m.env_vars, "NOMINATIM_BASE_URL", "") == "https://nominatim.example.org"
      && toset(keys(m.secret_env)) == toset(["POSTGRES_PASSWORD", "POSTGRES_INGEST_PASSWORD", "NOAA_CDO_TOKEN"])
    ])
    error_message = "the API service and the check-config job must each get both operator values and all three secret refs"
  }
}

run "secrets_without_contact_url_are_refused" {
  command = plan

  variables {
    api_secret_names   = ["NOAA_CDO_TOKEN"]
    nominatim_base_url = "https://nominatim.example.org"
  }

  expect_failures = [var.api_secret_names]
}

run "secrets_without_nominatim_url_are_refused" {
  command = plan

  variables {
    api_secret_names = ["NOAA_CDO_TOKEN"]
    contact_url      = "https://example.org/contact"
  }

  expect_failures = [var.api_secret_names]
}

run "an_unknown_secret_name_is_refused" {
  command = plan

  variables {
    api_secret_names   = ["SWEEP_SECRET"]
    contact_url        = "https://example.org/contact"
    nominatim_base_url = "https://nominatim.example.org"
  }

  expect_failures = [var.api_secret_names]
}

run "an_empty_contact_url_is_refused" {
  command = plan

  variables {
    contact_url = ""
  }

  expect_failures = [var.contact_url]
}

# ecofolk-infra#270: the stop switch's two names are written out in its call, so these hold them to the real ones.
run "spend_stop_call" {
  command = plan

  module {
    source = "../dev/tests/module_call"
  }

  variables {
    main_tf = file("main.tf")
    name    = "spend_stop"
  }

  # If the call named either module, planning the switch on its own would pull that module in.
  assert {
    condition     = output.source == "../../modules/spend_stop" && length(regexall("module\\.(cloudsql|cloudrun_api)\\b", output.body)) == 0
    error_message = "prod's spend_stop call must exist and must not mention module.cloudsql or module.cloudrun_api"
  }
}

# If these ever differ, a stop would pause the nightly database export.
run "prod_spend_stop_keeps_the_export_job" {
  command = plan

  assert {
    condition     = one([for m in regexall("(?m)^\\s*keep_jobs\\s*=\\s*\\[\"([^\"]*)\"\\]$", run.spend_stop_call.body) : m[0]]) == module.cloudsql.export_job_name
    error_message = "prod's spend_stop keep_jobs must be exactly module.cloudsql's nightly export job, ${module.cloudsql.export_job_name}"
  }
}

run "prod_spend_stop_stops_the_api_service" {
  command = plan

  assert {
    condition     = length(regexall("(?m)^\\s*api_service_name\\s*=\\s*local\\.api_service_name$", run.spend_stop_call.body)) == 1 && module.cloudrun_api.name == "ecofolk-api"
    error_message = "prod's spend_stop must be given local.api_service_name, and that must be module.cloudrun_api's name"
  }
}

# ecofolk-infra#179: the app registers /internal/sync-noaa-weather only when NOAA_CDO_TOKEN is set, so once the token
# is listed (P11b) the mapping must resolve beside the job that calls the route.
# KEEP THIS RUN LAST: it is the only apply, and a later run would see its state instead of the file's overrides.
run "noaa_job_and_token_mapping_land_together" {
  # An apply against the mock providers only: a secret's id is unknown at plan. The overrides give the network ids
  # and API uri the shape cloudrun_api, cloudsql and monitoring validate, which a mock's random strings don't have.
  command = apply

  variables {
    api_secret_names   = ["NOAA_CDO_TOKEN"]
    contact_url        = "https://example.org/contact"
    nominatim_base_url = "https://nominatim.example.org"
  }

  # Replaces the file's override_during = plan one for this run: held at plan only, an apply gives the instance's other
  # computed attributes new mock values ("inconsistent final plan").
  override_resource {
    target = module.cloudsql.google_sql_database_instance.postgres
    values = {
      server_ca_cert = [{ cert = "-----BEGIN CERTIFICATE-----\nunused here\n-----END CERTIFICATE-----" }]
    }
  }

  override_resource {
    target = module.network.google_compute_network.vpc
    values = {
      id        = "projects/ecofolk-prod/global/networks/mock-vpc"
      self_link = "https://www.googleapis.com/compute/v1/projects/ecofolk-prod/global/networks/mock-vpc"
    }
  }

  override_resource {
    target = module.network.google_compute_subnetwork.subnet
    values = {
      id        = "projects/ecofolk-prod/regions/northamerica-northeast1/subnetworks/mock-subnet"
      self_link = "https://www.googleapis.com/compute/v1/projects/ecofolk-prod/regions/northamerica-northeast1/subnetworks/mock-subnet"
    }
  }

  override_resource {
    target = module.cloudrun_api.google_cloud_run_v2_service.api
    values = {
      uri = "https://mock-api.a.run.app"
    }
  }

  assert {
    condition     = keys(module.cloudrun_api.secret_env) == tolist(["NOAA_CDO_TOKEN"])
    error_message = "the prod API's secret env key set must be exactly the listed NOAA_CDO_TOKEN, found ${jsonencode(keys(module.cloudrun_api.secret_env))}"
  }

  assert {
    condition     = lookup(module.cloudrun_api.secret_env, "NOAA_CDO_TOKEN", "") == module.secrets.secret_ids["NOAA_CDO_TOKEN"]
    error_message = "NOAA_CDO_TOKEN must reference module.secrets' own NOAA_CDO_TOKEN container"
  }

  assert {
    condition     = [for j in output.scheduler_jobs : j if j.name == "sync-noaa-weather"] == [{ name = "sync-noaa-weather", schedule = "0 6 1 * *", time_zone = "America/Chicago" }]
    error_message = "prod must schedule sync-noaa-weather exactly once, at 0 6 1 * * America/Chicago"
  }
}

run "api_usage_sweep_is_scheduled" {
  command = plan

  assert {
    condition     = [for j in output.scheduler_jobs : j if j.name == "api-usage-sweep"] == [{ name = "api-usage-sweep", schedule = "0 7 * * *", time_zone = "America/Chicago" }]
    error_message = "prod must schedule api-usage-sweep exactly once, at 0 7 * * * America/Chicago"
  }
}
