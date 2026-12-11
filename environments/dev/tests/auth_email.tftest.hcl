# ecofolk-infra#221 (Architect, 2026-12-11): email and password sign-in is OFF on dev, by the module's default. An enabled
# project accepts accounts:signUp from anyone holding the public web API key, even though the API refuses those tokens.
# Terraform owns it, so no console toggle and no drift. The environment must not override the default.
#
# Mutation check (by hand): set email_password_enabled = true on module.auth in environments/dev/main.tf; both asserts fail.
#
# Run by CI (the tf-test job loops over environments/*). To run it locally:
#   terraform -chdir=environments/dev init -backend=false && terraform -chdir=environments/dev test
mock_provider "google" {}
mock_provider "google-beta" {}

override_resource {
  target = module.web_hosting.google_firebase_project.this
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

run "dev_email_sign_in_is_off" {
  command = plan

  assert {
    condition     = module.auth.email_password_enabled == false
    error_message = "dev's email and password sign-in must be OFF (ecofolk-infra#221): it is the module default and the environment must not override it"
  }
}

run "dev_does_not_override_the_default" {
  command = plan

  module {
    source = "./tests/module_call"
  }

  variables {
    main_tf = file("main.tf")
    name    = "auth"
  }

  # Guard the guard: the call was found, so an empty body cannot pass the next assert.
  assert {
    condition     = output.source == "../../modules/auth"
    error_message = "the module \"auth\" call was not found in environments/dev/main.tf, so the override check proves nothing"
  }

  assert {
    condition     = length(regexall("email_password_enabled", output.body)) == 0
    error_message = "environments/dev must not set email_password_enabled on module.auth: the secure default is the value (ecofolk-infra#221)"
  }
}
