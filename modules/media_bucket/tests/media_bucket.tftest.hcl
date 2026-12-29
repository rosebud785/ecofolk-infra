# Issue #21 AC (Architect re-spec 2026-10-09, GCS): with a mock provider (no credentials, no GCP), assert
# the region, uniform access and public access prevention enforced, exactly one lifecycle rule (abort
# incomplete multipart uploads at age 1) and no Delete action, a 7-day soft delete, and no *_iam_*
# resource in the module.
mock_provider "google" {
  mock_resource "google_storage_bucket" {
    defaults = {
      url = "gs://ecofolk-dev-media"
    }
  }
}

variables {
  project_id = "ecofolk-dev"
  env        = "dev"
}

run "bucket_region_pinned_and_named" {
  command = plan

  assert {
    condition     = google_storage_bucket.media.location == "NORTHAMERICA-NORTHEAST1"
    error_message = "bucket must be in NORTHAMERICA-NORTHEAST1 (Montréal)"
  }

  assert {
    condition     = google_storage_bucket.media.name == "ecofolk-dev-media"
    error_message = "bucket must be named <project_id>-media"
  }

  assert {
    condition     = google_storage_bucket.media.project == "ecofolk-dev"
    error_message = "bucket must be created in var.project_id"
  }

  assert {
    condition     = google_storage_bucket.media.storage_class == "STANDARD"
    error_message = "storage_class must be STANDARD"
  }
}

run "bucket_is_private" {
  command = plan

  assert {
    condition     = google_storage_bucket.media.uniform_bucket_level_access == true
    error_message = "uniform_bucket_level_access must be true"
  }

  assert {
    condition     = google_storage_bucket.media.public_access_prevention == "enforced"
    error_message = "public_access_prevention must be enforced"
  }

  assert {
    condition     = length(google_storage_bucket.media.cors) == 0
    error_message = "no CORS: the browser never talks to the bucket"
  }

  assert {
    condition     = google_storage_bucket.media.force_destroy == false
    error_message = "force_destroy must be false"
  }
}

run "versioning_off" {
  command = plan

  assert {
    condition     = length(google_storage_bucket.media.versioning) == 1 && one(google_storage_bucket.media.versioning).enabled == false
    error_message = "versioning must be declared and disabled"
  }
}

run "only_lifecycle_rule_aborts_multipart_uploads_at_age_1" {
  command = plan

  assert {
    condition     = length(google_storage_bucket.media.lifecycle_rule) == 1
    error_message = "expected exactly one lifecycle rule"
  }

  assert {
    condition = length([
      for r in google_storage_bucket.media.lifecycle_rule : r
      if one(r.action).type == "AbortIncompleteMultipartUpload" && one(r.condition).age == 1
    ]) == 1
    error_message = "the lifecycle rule must be AbortIncompleteMultipartUpload at age 1"
  }

  assert {
    condition = alltrue([
      for r in google_storage_bucket.media.lifecycle_rule : alltrue([for a in r.action : a.type != "Delete"])
    ])
    error_message = "no lifecycle rule may Delete: the app owns retention (ecofolk#310)"
  }
}

run "soft_delete_is_7_days" {
  command = plan

  assert {
    condition     = length(google_storage_bucket.media.soft_delete_policy) == 1 && one(google_storage_bucket.media.soft_delete_policy).retention_duration_seconds == 604800
    error_message = "soft delete must be declared at 604800s (7 days)"
  }
}

run "labels_include_env" {
  command = plan

  assert {
    condition     = google_storage_bucket.media.labels["env"] == "dev"
    error_message = "labels must include env = var.env"
  }
}

# ecofolk-infra#164: the module declares no IAM, so the role the API's runtime SA must hold on this bucket is
# recorded in main.tf's LOCAL FOLLOW-UP comment. It must name objectUser and must not name objectAdmin as the grant.
run "follow_up_names_object_user_not_object_admin" {
  command = plan

  assert {
    condition     = can(regex("roles/storage\\.objectUser \\(not objectAdmin", file("${path.module}/main.tf")))
    error_message = "the LOCAL FOLLOW-UP must name roles/storage.objectUser as the API runtime SA's role (#164)"
  }

  # Known-wrong: the pre-#164 wording granted objectAdmin. Only the "not objectAdmin" mention may remain.
  assert {
    condition     = !can(regex("roles/storage\\.objectAdmin for", file("${path.module}/main.tf")))
    error_message = "main.tf must not say the API SA is granted roles/storage.objectAdmin (#164)"
  }
}

run "module_declares_no_iam_or_key" {
  command = plan

  assert {
    condition = alltrue([
      for f in fileset(path.module, "*.tf") :
      !can(regex("resource\\s+\"google_[a-z_]*(_iam_[a-z_]*|_hmac_key)\"", file("${path.module}/${f}")))
    ])
    error_message = "the module must declare no *_iam_* resource and no HMAC key: bucket access is local follow-up L-RUN"
  }

  # Guard the guard: the scan above must actually see the module's files.
  assert {
    condition     = contains(fileset(path.module, "*.tf"), "main.tf")
    error_message = "the IAM scan found no main.tf, so it proves nothing"
  }
}

run "outputs" {
  command = apply

  assert {
    condition     = output.bucket_name == "ecofolk-dev-media"
    error_message = "bucket_name output must be <project_id>-media"
  }

  assert {
    condition     = output.bucket_url == "gs://ecofolk-dev-media"
    error_message = "bucket_url output must be the bucket's url"
  }
}

run "rejects_other_region" {
  command = plan

  variables {
    region = "northamerica-northeast2"
  }

  expect_failures = [var.region]
}

run "rejects_unknown_env" {
  command = plan

  variables {
    env = "staging"
  }

  expect_failures = [var.env]
}

# Issue #13: env. dev keeps the bucket name; qa would get its own -qa bucket; the env label follows var.env.

run "env_dev_keeps_its_names_and_labels" {
  command = plan

  assert {
    condition     = google_storage_bucket.media.name == "ecofolk-dev-media" && google_storage_bucket.media.labels.env == "dev"
    error_message = "dev must keep ecofolk-dev-media, labelled env = dev"
  }

  assert {
    condition     = output.resource_names == ["google_storage_bucket/ecofolk-dev-media"]
    error_message = "resource_names must be every name the module sets (#13), got ${jsonencode(output.resource_names)}"
  }
}

run "env_qa_suffixes_names_and_labels" {
  command = plan

  variables {
    env = "qa"
  }

  assert {
    condition     = google_storage_bucket.media.name == "ecofolk-dev-media-qa" && google_storage_bucket.media.labels.env == "qa"
    error_message = "qa must get ecofolk-dev-media-qa, labelled env = qa"
  }

  assert {
    condition     = output.resource_names == ["google_storage_bucket/ecofolk-dev-media-qa"]
    error_message = "resource_names must be every name the module sets (#13), got ${jsonencode(output.resource_names)}"
  }
}

run "env_refuses_staging" {
  command = plan

  variables {
    env = "staging"
  }

  expect_failures = [var.env]
}

# ecofolk-infra#299: versioning is off by default (dev and qa unchanged) and on for prod, with one more rule that
# deletes only ARCHIVED (noncurrent) versions after 14 days noncurrent (14 + the 7-day soft delete = about 21 days, the Privacy page's "about three weeks", #302).
run "versioning_with_the_default_off_adds_no_delete_rule" {
  command = plan

  assert {
    condition     = output.protections.versioning_enabled == false && length(output.protections.noncurrent_delete_days) == 0
    error_message = "by default: versioning off and no noncurrent-delete rule"
  }
}

run "versioning_on_keeps_noncurrent_versions_14_days" {
  command = plan

  variables {
    versioning_enabled = true
  }

  assert {
    condition     = output.protections.versioning_enabled == true && output.protections.noncurrent_delete_days == [14]
    error_message = "versioning on must add exactly one noncurrent-delete rule at 14 days"
  }

  assert {
    condition     = length(google_storage_bucket.media.lifecycle_rule) == 2
    error_message = "versioning on: the multipart abort rule plus the noncurrent-delete rule, nothing else"
  }

  # The Delete rule must only ever select a noncurrent version, never a live object (ecofolk#310: the app owns retention).
  assert {
    condition = alltrue([
      for r in google_storage_bucket.media.lifecycle_rule :
      one(r.action).type != "Delete" || (one(r.condition).with_state == "ARCHIVED" && one(r.condition).days_since_noncurrent_time == 14)
    ])
    error_message = "a Delete rule must select ARCHIVED (noncurrent) versions only, keyed on days_since_noncurrent_time"
  }
}

# The Privacy page says deleted data leaves our backups "within about three weeks", and ecofolk-infra#294 set the
# export bucket's noncurrent versions to 21 days for it. Deleted media is gone after the noncurrent rule plus the soft
# delete, so those two must add up to 21 days. Changing either number fails here and asks for a ruling (#302).
run "noncurrent_retention_plus_soft_delete_is_21_days" {
  command = plan

  variables {
    versioning_enabled = true
  }

  assert {
    condition     = output.protections.noncurrent_delete_days[0] + one(google_storage_bucket.media.soft_delete_policy).retention_duration_seconds / 86400 == 21
    error_message = "noncurrent retention + soft delete must be 21 days (the Privacy page's three weeks, #294/#302)"
  }
}

run "versioning_retention_follows_the_variable" {
  command = plan

  variables {
    versioning_enabled                = true
    noncurrent_version_retention_days = 45
  }

  assert {
    condition     = output.protections.noncurrent_delete_days == [45]
    error_message = "retention must follow noncurrent_version_retention_days"
  }
}

run "known_wrong_zero_day_retention_is_refused" {
  command = plan

  variables {
    versioning_enabled                = true
    noncurrent_version_retention_days = 0
  }

  expect_failures = [var.noncurrent_version_retention_days]
}
