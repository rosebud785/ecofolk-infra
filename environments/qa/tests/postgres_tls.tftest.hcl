# ecofolk-infra#194 (Architect rulings on ecofolk#1480): QA's API service and migrate job get POSTGRES_SSL=verify with
# the CA and certificate name of DEV's instance, the one QA connects to.
#
# Mutation check (by hand): in environments/qa/main.tf drop env_vars from module.cloudrun_api; the assert fails.
#
# Run by CI (the tf-test job loops over environments/*). To run it locally:
#   terraform -chdir=environments/qa init -backend=false && terraform -chdir=environments/qa test
mock_provider "google" {}
mock_provider "google-beta" {}

override_data {
  target = data.google_compute_network.dev
  values = {
    id = "projects/ecofolk-dev/global/networks/ecofolk"
  }
}

override_data {
  target = data.google_compute_subnetwork.dev
  values = {
    id = "projects/ecofolk-dev/regions/northamerica-northeast1/subnetworks/ecofolk-northamerica-northeast1"
  }
}

# Two CA entries, as during a rotation, so the concatenation is asserted. Placeholder text, not certificates.
override_data {
  target = data.google_sql_database_instance.dev
  values = {
    name = "ecofolk-pg"
    server_ca_cert = [
      { cert = "-----BEGIN CERTIFICATE-----\nfirst\n-----END CERTIFICATE-----\n" },
      { cert = "-----BEGIN CERTIFICATE-----\nsecond\n-----END CERTIFICATE-----" },
    ]
  }
}

variables {
  project_id = "ecofolk-dev"
}

run "both_runtimes_get_verified_postgres_tls" {
  command = plan

  assert {
    condition = alltrue([
      for env_vars in [module.cloudrun_api.env_vars, module.migrate_job.env_vars] :
      lookup(env_vars, "POSTGRES_SSL", "") == "verify"
      && lookup(env_vars, "POSTGRES_SSL_CA", "") == "-----BEGIN CERTIFICATE-----\nfirst\n-----END CERTIFICATE-----\n-----BEGIN CERTIFICATE-----\nsecond\n-----END CERTIFICATE-----"
      && lookup(env_vars, "POSTGRES_SSL_SERVERNAME", "") == "ecofolk-dev:ecofolk-pg"
    ])
    error_message = "QA's API service and migrate job must each get POSTGRES_SSL=verify, every server CA PEM of dev's instance and that instance's certificate name"
  }
}
