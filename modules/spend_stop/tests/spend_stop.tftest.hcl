# ecofolk-infra#270, with a mock provider (no credentials, no GCP): the names, the region, what the workflow
# is told, the trigger wiring, and that the module never names billing, a database role or the other switch.
# The rules inside workflow.yaml are tested by tests/test_workflow.py.
mock_provider "google" {}

variables {
  project_id            = "ecofolk-prod"
  env                   = "prod"
  api_service_name      = "ecofolk-api"
  keep_jobs             = ["ecofolk-sql-export"]
  notification_channels = ["projects/ecofolk-prod/notificationChannels/1234567890"]
}

run "one_name_for_topic_workflow_and_trigger_in_montreal" {
  command = plan

  assert {
    condition = alltrue([for n in [
      google_pubsub_topic.budget.name,
      google_workflows_workflow.spend_stop.name,
      google_eventarc_trigger.budget.name,
    ] : n == "ecofolk-prod-spend-stop"])
    error_message = "the topic, workflow and trigger must all be named ecofolk-<env>-spend-stop"
  }

  assert {
    condition     = google_workflows_workflow.spend_stop.region == "northamerica-northeast1" && google_eventarc_trigger.budget.location == "northamerica-northeast1" && google_pubsub_topic.budget.message_storage_policy[0].allowed_persistence_regions == tolist(["northamerica-northeast1"])
    error_message = "everything regional must be in northamerica-northeast1"
  }
}

run "the_workflow_is_told_what_to_act_on" {
  command = plan

  assert {
    condition = google_workflows_workflow.spend_stop.user_env_vars == tomap({
      BUDGET_NAME      = "ecofolk-prod-spend-stop"
      STOP_PERCENT     = "80"
      API_SERVICE      = "projects/ecofolk-prod/locations/northamerica-northeast1/services/ecofolk-api"
      SCHEDULER_PARENT = "projects/ecofolk-prod/locations/northamerica-northeast1"
      KEEP_JOBS        = "ecofolk-sql-export"
    })
    error_message = "the workflow's settings are not what the module promises"
  }

  # The address is assembled with format() so no literal account address sits in this public repo.
  assert {
    condition     = google_workflows_workflow.spend_stop.service_account == format("%s@%s.iam.gserviceaccount.com", "ecofolk-spend-stop", "ecofolk-prod") && google_eventarc_trigger.budget.service_account == google_workflows_workflow.spend_stop.service_account
    error_message = "the workflow and its trigger must run as the one named account"
  }
}

run "the_topic_starts_the_workflow" {
  command = apply

  assert {
    condition     = google_eventarc_trigger.budget.transport[0].pubsub[0].topic == google_pubsub_topic.budget.id && google_eventarc_trigger.budget.destination[0].workflow == google_workflows_workflow.spend_stop.id
    error_message = "the trigger must carry the budget topic to the workflow"
  }
}

run "enables_only_its_four_apis" {
  command = plan

  assert {
    condition     = toset(keys(google_project_service.apis)) == toset(["eventarc.googleapis.com", "pubsub.googleapis.com", "workflowexecutions.googleapis.com", "workflows.googleapis.com"])
    error_message = "the module enables the Workflows, Workflow Executions, Eventarc and Pub/Sub APIs and nothing else"
  }
}

# Policy (Architect spec on #270): this switch never reaches billing or the database, and shares nothing with
# the other switch.
run "never_names_billing_a_database_role_or_the_other_switch" {
  command = plan

  assert {
    condition = alltrue([
      for text in [for f in ["main.tf", "variables.tf", "outputs.tf", "workflow.yaml"] : lower(file("${path.module}/${f}"))] :
      length(regexall("cloudbilling|billingaccount|billinginfo|billing_v1|roles/billing|roles/cloudsql|sqladmin|killswitch", text)) == 0
    ])
    error_message = "spend_stop must never name the billing API, a billing or Cloud SQL role, or the other switch"
  }
}

run "rejects_a_stop_percent_over_100" {
  command = plan

  variables {
    stop_percent = 120
  }

  expect_failures = [var.stop_percent]
}

run "rejects_no_kept_job" {
  command = plan

  variables {
    keep_jobs = []
  }

  expect_failures = [var.keep_jobs]
}

run "rejects_a_namespace_env" {
  command = plan

  variables {
    env = "qa"
  }

  expect_failures = [var.env]
}
