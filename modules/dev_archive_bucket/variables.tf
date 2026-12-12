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
  description = "GCP project id that owns the bucket. The bucket is named <project_id>-dev-archive (globally unique). No default."
}

variable "env" {
  type        = string
  description = "Environment: prod only, since the archive lives in prod's project. Sets the `env` label."

  validation {
    condition     = var.env == "prod"
    error_message = "env must be \"prod\": the dev archive lives in prod's project only."
  }
}
