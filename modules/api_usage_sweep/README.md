# modules/api_usage_sweep (ecofolk-infra#244, ecofolk#636)

One Cloud Scheduler job, `api-usage-sweep`, that POSTs `{api_url}/internal/sweep-api-usage` at `0 7 * * *`
America/Chicago (07:00 CT, the app's registry cadence), outside #14's 22:15–04:45 CT dev Cloud SQL stop
(`docs/alerting-policy.md`). The app's job deletes API usage rows older than 90 days.

| input | default | dev (`environments/dev`) |
| --- | --- | --- |
| `api_url` | none | `module.cloudrun_api.uri` |
| `invoker_sa_email` | none | the existing sweep invoker, `sweep-invoker@<project>.iam.gserviceaccount.com` |

- **The schedule is fixed, not an input.** Changing it means changing `main.tf` and the test together.
- **Same credential as `modules/idle_sit_sweep`.** An `oidc_token` for `invoker_sa_email`, audience = the
  endpoint URL; no static secret, no header. No IAM here.

## Read-back

```bash
gcloud scheduler jobs describe api-usage-sweep --project=<project> \
  --location=northamerica-northeast1 \
  --format="value(name,schedule,timeZone,state,httpTarget.httpMethod,httpTarget.uri,httpTarget.oidcToken.serviceAccountEmail,httpTarget.oidcToken.audience)"
```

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
| [google_cloud_scheduler_job.sweep](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/cloud_scheduler_job) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| api_url | Base URL of the API (https://<host>, no path, no trailing slash); pass module.cloudrun_api.uri. | `string` | n/a | yes |
| env | Environment: dev, qa or prod. Sets the `env` label; qa (a namespace inside ecofolk-dev, #13) also suffixes each resource name with -qa. | `string` | n/a | yes |
| invoker_sa_email | Email of the existing sweep invoker service account (<id>@<project>.iam.gserviceaccount.com). | `string` | n/a | yes |
| project_id | GCP project id that owns the Scheduler job. | `string` | n/a | yes |
| region | Cloud Scheduler region. Must always be northamerica-northeast1 (Montréal), ef#391. | `string` | `"northamerica-northeast1"` | no |

## Outputs

| Name | Description |
|------|-------------|
| audience | The OIDC audience the job's ID token carries (the endpoint URL); the API must expect exactly this. |
| job_name | Name of the api-usage-sweep Cloud Scheduler job. |
| resource_names | Every resource name this module sets, as <type>/<name> (#13's dev/qa collision test). |
| scheduler_jobs | This module's Cloud Scheduler jobs (name, schedule, time_zone), for environments/dev's stop-window test (#99). |
| uri | The URL the job POSTs to; equals audience (#114's test asserts it). |
<!-- END_TF_DOCS -->
