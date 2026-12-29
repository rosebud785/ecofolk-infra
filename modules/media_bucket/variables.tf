# Same region pin as modules/project/variables.tf (ef#391): the validation refuses any other value, and
# scripts/check-region-pin.sh covers anything hardcoded around it.
variable "region" {
  type        = string
  default     = "northamerica-northeast1" # Montréal — do not change (ef#391)
  description = "Bucket location (lower-case; the bucket gets it upper-cased). Must always be northamerica-northeast1 (Montréal), ef#391."

  validation {
    condition     = var.region == "northamerica-northeast1"
    error_message = "region must be \"northamerica-northeast1\" (Montréal) — this is a hard constraint, not a default to change. See ef#391."
  }
}

variable "project_id" {
  type        = string
  description = "GCP project id that owns the bucket. The bucket is named <project_id>-media (globally unique). No default."
}

# #13: dev, qa or prod. qa uses a prefix in dev's bucket rather than calling this module, but a qa call
# would get its own <project_id>-media-qa bucket, never dev's.
variable "env" {
  type        = string
  description = "Environment: dev, qa or prod. Sets the `env` label; qa (a namespace inside ecofolk-dev, #13) also suffixes each resource name with -qa."

  validation {
    condition     = contains(["dev", "qa", "prod"], var.env)
    error_message = "env must be \"dev\", \"qa\" or \"prod\"."
  }
}

# ecofolk-infra#299 (homeass#6739 audit): launch-day user uploads deserve more than a 7-day soft delete.
variable "versioning_enabled" {
  type        = bool
  default     = false
  description = "Keep overwritten and deleted objects as noncurrent versions, deleted after noncurrent_version_retention_days. Off in dev and qa; prod turns it on."
}

# 14 days here + the bucket's 7-day soft delete (soft_delete_seconds in main.tf) = about 21 days until deleted media is
# fully gone. That is what the Privacy page promises ("within about three weeks") and what ecofolk-infra#294 set
# for the export bucket's noncurrent versions (21 days), so the three can't drift apart (Architect, #302).
variable "noncurrent_version_retention_days" {
  type        = number
  default     = 14
  description = "Days a noncurrent version is kept before the lifecycle rule deletes it. Only used with versioning_enabled."

  validation {
    condition     = var.noncurrent_version_retention_days >= 1 && var.noncurrent_version_retention_days == floor(var.noncurrent_version_retention_days)
    error_message = "noncurrent_version_retention_days must be a whole number of days, at least 1."
  }
}
