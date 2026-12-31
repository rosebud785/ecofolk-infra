# main.tf — the spending stop switch (ecofolk-infra#270): a Pub/Sub topic for one budget's notifications, an
# Eventarc trigger, and a Google Cloud Workflow (workflow.yaml) that, once the month's actual cost reaches
# var.stop_percent of the budget, sets the API to zero instances and pauses the scheduled jobs other than
# var.keep_jobs.
#
# It only stops things. Nothing is deleted, no data store is touched, and it never turns anything back on.
# Not here (by hand): the budget, pointing it at this topic, the account and every grant. This repo writes
# no IAM.
locals {
  # The topic, workflow, trigger and budget all have this name. Budget messages carry no project id, so the
  # exact budget name is the match.
  name = "ecofolk-${var.env}-spend-stop"

  service_account_email = "${var.service_account_id}@${var.project_id}.iam.gserviceaccount.com"

  apis = [
    "eventarc.googleapis.com",
    "pubsub.googleapis.com",
    "workflowexecutions.googleapis.com",
    "workflows.googleapis.com",
  ]

  labels = {
    env       = var.env
    component = "spend-stop"
  }

  log_scope = "resource.type=\"workflows.googleapis.com/Workflow\" AND resource.labels.workflow_id=\"${local.name}\""
}

resource "google_project_service" "apis" {
  for_each = toset(local.apis)

  project = var.project_id
  service = each.value

  disable_on_destroy = false
}

# The budget (created by hand) publishes its notifications here. Messages are stored in Montréal only.
resource "google_pubsub_topic" "budget" {
  project = var.project_id
  name    = "ecofolk-${var.env}-spend-stop"

  message_storage_policy {
    allowed_persistence_regions = [var.region]
  }

  labels = local.labels

  depends_on = [google_project_service.apis]
}

resource "google_workflows_workflow" "spend_stop" {
  project         = var.project_id
  region          = var.region
  name            = "ecofolk-${var.env}-spend-stop"
  description     = "Stops the API and the scheduled jobs when the month's cost reaches the set share of the budget (ecofolk-infra#270)."
  service_account = local.service_account_email
  call_log_level  = "LOG_ERRORS_ONLY"
  source_contents = file("${path.module}/workflow.yaml")

  # Everything the workflow acts on comes from here, never from a message.
  user_env_vars = {
    BUDGET_NAME      = local.name
    STOP_PERCENT     = tostring(var.stop_percent)
    API_SERVICE      = "projects/${var.project_id}/locations/${var.region}/services/${var.api_service_name}"
    SCHEDULER_PARENT = "projects/${var.project_id}/locations/${var.region}"
    KEEP_JOBS        = join(",", var.keep_jobs)
  }

  labels = local.labels

  depends_on = [google_project_service.apis]
}

resource "google_eventarc_trigger" "budget" {
  project         = var.project_id
  location        = var.region
  name            = "ecofolk-${var.env}-spend-stop"
  service_account = local.service_account_email

  matching_criteria {
    attribute = "type"
    value     = "google.cloud.pubsub.topic.v1.messagePublished"
  }

  destination {
    workflow = google_workflows_workflow.spend_stop.id
  }

  transport {
    pubsub {
      topic = google_pubsub_topic.budget.id
    }
  }

  labels = local.labels

  depends_on = [google_project_service.apis]
}

# A stop. Its own policy: a shared one's hourly email could be used up by an error just before the stop.
resource "google_monitoring_alert_policy" "stopped" {
  project               = var.project_id
  display_name          = "EcoFolk: the spending stop switch stopped something"
  combiner              = "OR"
  notification_channels = var.notification_channels
  user_labels           = { env = var.env }

  conditions {
    display_name = "The switch stopped something"

    condition_matched_log {
      filter = "${local.log_scope} AND jsonPayload.event=\"spend_stop.changed\""
    }
  }

  alert_strategy {
    notification_rate_limit {
      period = "3600s"
    }
    auto_close = "86400s"
  }

  documentation {
    mime_type = "text/markdown"
    content   = <<-EOT
      **What happened:** the spending stop switch (`${local.name}`) stopped something because the month's cost reached its limit. A stop takes the app down on purpose. Nothing is deleted.

      **First thing to do:** open Workflows → `${local.name}` → Executions and read the results. While the switch has stopped production, nobody deploys or applies. Find the cause of the cost before restarting.
    EOT
  }
}

# A logged error: a failed action, or a message that could not be read.
resource "google_monitoring_alert_policy" "error" {
  project               = var.project_id
  display_name          = "EcoFolk: the spending stop switch logged an error"
  combiner              = "OR"
  notification_channels = var.notification_channels
  user_labels           = { env = var.env }

  conditions {
    display_name = "The switch logged an error"

    condition_matched_log {
      filter = "${local.log_scope} AND severity>=ERROR"
    }
  }

  alert_strategy {
    notification_rate_limit {
      period = "3600s"
    }
    auto_close = "86400s"
  }

  documentation {
    mime_type = "text/markdown"
    content   = "The spending stop switch (`${local.name}`) logged an error: an action failed, or a message could not be read. Open Workflows → `${local.name}` → Executions and read the `spend_stop.*` log lines."
  }
}

# A run that failed outright (a crash writes no line of ours).
resource "google_monitoring_alert_policy" "run_failed" {
  project               = var.project_id
  display_name          = "EcoFolk: a spending stop switch run failed"
  combiner              = "OR"
  notification_channels = var.notification_channels
  user_labels           = { env = var.env }

  conditions {
    display_name = "A workflow execution finished as FAILED"

    condition_threshold {
      filter = join(" AND ", [
        "metric.type=\"workflows.googleapis.com/finished_execution_count\"",
        "metric.labels.status=\"FAILED\"",
        local.log_scope,
      ])
      comparison      = "COMPARISON_GT"
      threshold_value = 0
      duration        = "0s"

      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_SUM"
      }

      trigger {
        count = 1
      }
    }
  }

  documentation {
    mime_type = "text/markdown"
    content   = "A run of the spending stop switch (`${local.name}`) failed, so it may not have stopped anything. Open Workflows → `${local.name}` → Executions for the error."
  }
}
