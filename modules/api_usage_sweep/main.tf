# main.tf — Cloud Scheduler job for the API usage sweep (ecofolk-infra#244; ecofolk#636, PR ecofolk#1612).
#
# The API counts its own outbound usage into hourly rows and keeps them 90 days; POST /internal/sweep-api-usage
# (ecofolk routes/internal.ts, job sweep-api-usage) deletes the older ones. Nothing fires it until this exists.
# One job POSTs {api_url}/internal/sweep-api-usage at 0 7 * * * America/Chicago, the app's registry cadence, and
# outside #14's 22:15–04:45 CT dev Cloud SQL stop (docs/alerting-policy.md), since the job writes the database.
# The schedule is fixed here, not a variable.
#
# Same pattern as modules/sync_health: a Google-signed OIDC ID token minted for var.invoker_sa_email,
# audience = the endpoint URL, no static secret and no header. The invoker is the EXISTING sweep invoker SA,
# passed in; nothing here creates a service account, a binding or an actAs grant.
#
# Needs cloudscheduler.googleapis.com (modules/project). No IAM here.
locals {
  # #13: dev and prod keep their names (each owns its project); a namespace env (qa) gets -<env>.
  env_suffix = contains(["dev", "prod"], var.env) ? "" : "-${var.env}"

  name      = "api-usage-sweep"
  time_zone = "America/Chicago"
  schedule  = "0 7 * * *"
  path      = "/internal/sweep-api-usage"
  endpoint  = "${var.api_url}${local.path}"
}

resource "google_cloud_scheduler_job" "sweep" {
  project     = var.project_id
  region      = var.region
  name        = "${local.name}${local.env_suffix}"
  description = "POSTs ${local.path} on the API to delete API usage rows older than 90 days (ecofolk-infra#244, ecofolk#636)."

  schedule  = local.schedule
  time_zone = local.time_zone

  http_target {
    http_method = "POST"
    uri         = local.endpoint

    oidc_token {
      service_account_email = var.invoker_sa_email
      audience              = local.endpoint
    }
  }
}
