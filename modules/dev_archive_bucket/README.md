# modules/dev_archive_bucket

The prod bucket for the encrypted backup of dev's user data: 90-day unlocked retention, deleted at day 91, no IAM (ecofolk-infra#223).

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
| [google_storage_bucket.dev_archive](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/storage_bucket) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| env | Environment: prod only, since the archive lives in prod's project. Sets the `env` label. | `string` | n/a | yes |
| project_id | GCP project id that owns the bucket. The bucket is named <project_id>-dev-archive (globally unique). No default. | `string` | n/a | yes |
| region | Bucket location (lower-case; the bucket gets it upper-cased). Must always be northamerica-northeast1 (Montréal), ef#391. | `string` | `"northamerica-northeast1"` | no |

## Outputs

| Name | Description |
|------|-------------|
| bucket_name | The archive bucket's name (<project_id>-dev-archive). |
| resource_names | Every resource name this module sets, as <type>/<name>. |
<!-- END_TF_DOCS -->
