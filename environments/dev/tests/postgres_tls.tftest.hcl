# ecofolk-infra#194 (Architect spec, ecofolk#1480 c7111841901): the API service, the check-config job and the migrate
# job all get POSTGRES_SSL=verify with the instance's own server CA and the name its server certificate carries. The
# app (ecofolk#1480) refuses to start on Cloud Run without all three, so one missing on one resource blocks deploys.
#
# Mutation check (by hand): in environments/dev/main.tf drop local.postgres_tls_env from module.migrate_job's merge;
# the first assert fails.
#
# Run by CI (the tf-test job loops over environments/*). To run it locally:
#   terraform -chdir=environments/dev init -backend=false && terraform -chdir=environments/dev test
mock_provider "google" {}
mock_provider "google-beta" {}

override_resource {
  target = module.web_hosting.google_firebase_project.this
}

# The CA as Cloud SQL would report it during a rotation, two entries, so the concatenation is asserted. Placeholder
# text, not certificates. override_during = plan makes the values known to a plan.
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

override_data {
  target = data.google_project.this
  values = {
    number = "1234567890"
  }
}

variables {
  project_id                       = "ecofolk-dev"
  alert_notification_channels      = ["projects/ecofolk-dev/notificationChannels/1234567890"]
  db_connection_failure_log_filter = "resource.type=\"cloud_run_revision\" AND jsonPayload.event=\"test.db_connect_failed\""
  media_write_failure_log_filter   = "resource.type=\"cloud_run_revision\" AND jsonPayload.event=\"test.media_write_failed\""
}

run "all_three_runtimes_get_verified_postgres_tls" {
  command = plan

  assert {
    condition = alltrue([
      for env_vars in [module.cloudrun_api.env_vars, module.check_config_job.env_vars, module.migrate_job.env_vars] :
      lookup(env_vars, "POSTGRES_SSL", "") == "verify"
      && lookup(env_vars, "POSTGRES_SSL_CA", "") == "-----BEGIN CERTIFICATE-----\nfirst\n-----END CERTIFICATE-----\n-----BEGIN CERTIFICATE-----\nsecond\n-----END CERTIFICATE-----"
      && lookup(env_vars, "POSTGRES_SSL_SERVERNAME", "") == "ecofolk-dev:ecofolk-pg"
    ])
    error_message = "the API service, the check-config job and the migrate job must each get POSTGRES_SSL=verify, every server CA PEM and the server certificate's CN <project>:<instance>"
  }
}
