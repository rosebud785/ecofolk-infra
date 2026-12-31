# modules/spend_stop — the spending stop switch

ecofolk-infra#270. A budget only sends alerts. This module stops the app when the month's cost reaches a
share of its budget, and nothing more: nothing is deleted, no data store is touched, and it never turns
anything back on.

## What it manages

A Pub/Sub topic, an Eventarc trigger and a Google Cloud Workflow ([`workflow.yaml`](workflow.yaml)), all
named `ecofolk-<env>-spend-stop` and all in Montréal, the four APIs they need, and three alerts (a stop, a logged error, a failed run).

## When it stops

Only when all of these hold: the message's budget name is exactly the name above; the cost and the budget
amount are numbers and the budget is above 0; cost is at least `stop_percent` (80) of the budget; and the
message is for the current month on US Pacific time. Anything else does nothing and logs one line.

## What it stops

1. The API service goes to manual scaling with 0 instances.
2. Every running scheduled job in the region is paused, except those in `keep_jobs` (the nightly export).

Each action is tried even if another fails, and each is safe to repeat. The website is not switched off.

## The result, and restarting

Every run returns the same JSON keys: `act`, `dry_run`, `reason`, `stopped` (`["api"]` or empty),
`paused_jobs` (full job resource names) and `failures`. A run that stopped also logs `spend_stop.result`. A repeat run pauses nothing new, so the jobs to resume are those of **all**
runs since the stop, not just the last.

To restart within the same month, **raise the budget first**, then restart. A late message still carrying the
old amount can stop it once more: if so, run the restart again. While the switch has stopped production,
nobody deploys or applies.

## Testing

`dry_run: true` in a run's input returns the decision and acts on nothing.

```bash
python3 -m unittest discover -s modules/spend_stop/tests -p 'test_*.py'
terraform -chdir=modules/spend_stop test
```

The Python tests run `workflow.yaml` through a local stand-in (`tests/sim.py`). That proves the rules and the
calls, not that Google accepts and evaluates the file the same way: the dev run proves that, along with the
trigger and the permissions.

## Not here

The budget, pointing it at the topic, the account and its grants are made by hand. This public repo writes no
IAM.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
|------|---------|
| terraform | >= 1.5.0 |
| google | ~> 5.0 |

## Providers

| Name | Version |
|------|---------|
| google | ~> 5.0 |

## Resources

| Name | Type |
|------|------|
| [google_eventarc_trigger.budget](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/eventarc_trigger) | resource |
| [google_monitoring_alert_policy.error](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.run_failed](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_monitoring_alert_policy.stopped](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/monitoring_alert_policy) | resource |
| [google_project_service.apis](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/project_service) | resource |
| [google_pubsub_topic.budget](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/pubsub_topic) | resource |
| [google_workflows_workflow.spend_stop](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/workflows_workflow) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| api_service_name | Name of the Cloud Run API service the switch sets to zero instances. | `string` | n/a | yes |
| env | Environment: "dev" or "prod". qa shares dev's project (#13), and the switch acts on a whole project, so there is no qa copy. | `string` | n/a | yes |
| keep_jobs | Cloud Scheduler job names the switch never pauses (the nightly database export). | `list(string)` | n/a | yes |
| notification_channels | Existing notification channel resource names for the alerts on a stop or a failed run. | `list(string)` | n/a | yes |
| project_id | GCP project id the switch runs in and acts on. It is never read from a message. No default: every caller states its own project. | `string` | n/a | yes |
| region | Region of the workflow, its trigger and the topic's message storage. Must always be northamerica-northeast1 (Montréal), ef#391. | `string` | `"northamerica-northeast1"` | no |
| service_account_id | Account id (the part before @) the workflow and its trigger run as. Made by hand, not here. | `string` | `"ecofolk-spend-stop"` | no |
| stop_percent | The switch stops once the month's actual cost is at or above this percentage of the budget amount carried by the message. | `number` | `80` | no |

## Outputs

| Name | Description |
|------|-------------|
| resource_names | Every resource this module names, as <type>/<name>. |
| topic_id | The budget topic (projects/<project>/topics/<name>), for wiring the budget by hand. |
| workflow_name | The workflow's name, which is also the topic's, the trigger's and the budget's. |
<!-- END_TF_DOCS -->
