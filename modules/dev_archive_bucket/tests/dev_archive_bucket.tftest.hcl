# ecofolk-infra#223: with a mock provider (no credentials, no GCP), assert the archive bucket's safety
# properties from ecofolk#1508 c7500352180.
mock_provider "google" {}

variables {
  project_id = "ecofolk-prod"
  env        = "prod"
}

run "named_placed_and_private" {
  command = plan

  assert {
    condition     = google_storage_bucket.dev_archive.name == "ecofolk-prod-dev-archive" && google_storage_bucket.dev_archive.project == "ecofolk-prod"
    error_message = "the bucket must be ecofolk-prod-dev-archive in var.project_id"
  }

  assert {
    condition     = google_storage_bucket.dev_archive.location == "NORTHAMERICA-NORTHEAST1"
    error_message = "the bucket must be in NORTHAMERICA-NORTHEAST1 (Montréal)"
  }

  assert {
    condition     = google_storage_bucket.dev_archive.uniform_bucket_level_access == true && google_storage_bucket.dev_archive.public_access_prevention == "enforced"
    error_message = "uniform bucket-level access and enforced public access prevention are required"
  }

  assert {
    condition     = google_storage_bucket.dev_archive.force_destroy == false
    error_message = "Terraform must never empty the archive"
  }
}

run "kept_90_days_unlocked_then_deleted" {
  command = plan

  assert {
    condition     = tonumber(google_storage_bucket.dev_archive.retention_policy[0].retention_period) == 7776000
    error_message = "the retention policy must be 90 days"
  }

  assert {
    condition     = google_storage_bucket.dev_archive.retention_policy[0].is_locked == false
    error_message = "the retention policy must not be locked (irreversible; Andy's decision)"
  }

  assert {
    condition     = length(google_storage_bucket.dev_archive.lifecycle_rule) == 1 && one(google_storage_bucket.dev_archive.lifecycle_rule[0].action).type == "Delete" && one(google_storage_bucket.dev_archive.lifecycle_rule[0].condition).age == 91
    error_message = "the one lifecycle rule must delete at day 91"
  }

  assert {
    condition     = google_storage_bucket.dev_archive.soft_delete_policy[0].retention_duration_seconds == 0
    error_message = "soft delete must be off, so day 91 means deleted"
  }
}

run "refuses_a_non_prod_env" {
  command = plan

  variables {
    env = "dev"
  }

  expect_failures = [var.env]
}
