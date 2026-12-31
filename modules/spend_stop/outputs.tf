output "topic_id" {
  value       = google_pubsub_topic.budget.id
  description = "The budget topic (projects/<project>/topics/<name>), for wiring the budget by hand."
}

output "workflow_name" {
  value       = google_workflows_workflow.spend_stop.name
  description = "The workflow's name, which is also the topic's, the trigger's and the budget's."
}

# The API enables are left out: enabling one is not a name anything can collide on, and dev's composition
# already enables two of these from another module.
output "resource_names" {
  value = [
    "google_pubsub_topic/${google_pubsub_topic.budget.name}",
    "google_workflows_workflow/${google_workflows_workflow.spend_stop.name}",
    "google_eventarc_trigger/${google_eventarc_trigger.budget.name}",
    "google_monitoring_alert_policy/${google_monitoring_alert_policy.stopped.display_name}",
    "google_monitoring_alert_policy/${google_monitoring_alert_policy.error.display_name}",
    "google_monitoring_alert_policy/${google_monitoring_alert_policy.run_failed.display_name}",
  ]
  description = "Every resource this module names, as <type>/<name>."
}
