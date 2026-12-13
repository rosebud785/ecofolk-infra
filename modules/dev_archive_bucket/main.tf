# main.tf — ecofolk-prod-dev-archive: the backup of dev's user data, taken at the prod cutover
# (ecofolk-infra#223; Architect spec ecofolk#1508 c7500352180, Andy's rulings c7500323992 and 90 days).
#
# "Only Andy can read it" is enforced by a key, not here: the files are encrypted with a passphrase only Andy
# holds, before they are uploaded. This module is the bucket only: private, no IAM resource, objects can't be
# deleted or replaced for 90 days, and are deleted at day 91.
#
# The retention policy is NOT locked (no Bucket Lock): locking is irreversible, so nobody could delete the data
# early, even on a deletion request. Locking it is Andy's decision, not a default.
#
# Soft delete is off, so "deleted at day 91" is true; GCS would otherwise keep the objects recoverable for 7
# more days. The retention policy is what guards against an accidental delete.
#
# Needs storage.googleapis.com (modules/project); callers order it with `depends_on`.
locals {
  env_suffix = var.env == "prod" ? "" : "-${var.env}"

  retention_days = 90
}

resource "google_storage_bucket" "dev_archive" {
  project       = var.project_id
  name          = "${var.project_id}-dev-archive${local.env_suffix}"
  location      = upper(var.region)
  storage_class = "STANDARD"

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  force_destroy = false

  retention_policy {
    retention_period = local.retention_days * 24 * 60 * 60
    is_locked        = false
  }

  soft_delete_policy {
    retention_duration_seconds = 0
  }

  lifecycle_rule {
    action {
      type = "Delete"
    }
    condition {
      age = local.retention_days + 1
    }
  }

  labels = {
    env       = var.env
    component = "dev-archive"
  }
}
