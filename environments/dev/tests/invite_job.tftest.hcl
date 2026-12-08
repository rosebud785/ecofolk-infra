# ecofolk#1505 row B1: the ecofolk-invite job. Run by CI (tf-test) and locally:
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

run "invite_job_wiring" {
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

# The module has no output for args, so they are read from the call's own text.
run "invite_job_runs_the_invite_entry" {
  command = plan

  module {
    source = "./tests/module_call"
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
