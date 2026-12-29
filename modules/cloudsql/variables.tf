# Same region pin as modules/project/variables.tf (ef#391): the validation refuses any other value, and
# scripts/check-region-pin.sh covers anything hardcoded around it.
variable "region" {
  type        = string
  default     = "northamerica-northeast1" # Montréal — do not change (ef#391)
  description = "Cloud SQL region. Must always be northamerica-northeast1 (Montréal), ef#391."

  validation {
    condition     = var.region == "northamerica-northeast1"
    error_message = "region must be \"northamerica-northeast1\" (Montréal) — this is a hard constraint, not a default to change. See ef#391."
  }
}

variable "project_id" {
  type        = string
  description = "GCP project id that owns the instance. No default: every caller states its own project."
}

variable "private_network" {
  type        = string
  description = "Self-link of the VPC the instance takes its private IP in; pass module.network.network_self_link."
}

variable "instance_name" {
  type        = string
  default     = "ecofolk-pg"
  description = "Cloud SQL instance name (lowercase letters, digits and hyphens)."

  validation {
    condition     = can(regex("^[a-z]([a-z0-9-]{0,96}[a-z0-9])?$", var.instance_name))
    error_message = "instance_name must start with a lowercase letter and contain only lowercase letters, digits and hyphens (max 98 chars)."
  }
}

variable "deletion_protection" {
  type        = bool
  default     = true
  description = "Sets both Terraform's deletion_protection and the instance's settings.deletion_protection_enabled."
}

# The policy (policy/module_vars.rego, #39) accepts var.tier only while this default is a literal on the
# tier allowlist (policy/data.json) and every caller omits tier or passes a literal on it.
variable "tier" {
  type        = string
  default     = "db-f1-micro"
  description = "Machine tier. Must be on the policy allowlist (policy/data.json); callers pass a literal or omit it."
}

# C2 (#2): the identity the export job's OAuth token is minted for. Created locally (L1(a)), never here.
variable "export_service_account_email" {
  type        = string
  description = "Email of the service account the nightly export job runs as (the ops-scheduler account in the dev project). Created locally, never here."

  validation {
    condition     = can(regex("^[^@\\s]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$", var.export_service_account_email))
    error_message = "export_service_account_email must be a service account email (<id>@<project>.iam.gserviceaccount.com)."
  }
}

# #13: dev, qa or prod. It is each resource's `env` label (where the type takes labels) and it suffixes
# each resource name: dev and prod each own a project, so their names stay as they are; qa is a namespace
# inside ecofolk-dev, so its names end in -qa and can't collide with dev's.
variable "env" {
  type        = string
  description = "Environment: dev, qa or prod. Sets the `env` label; qa (a namespace inside ecofolk-dev, #13) also suffixes each resource name with -qa."

  validation {
    condition     = contains(["dev", "qa", "prod"], var.env)
    error_message = "env must be \"dev\", \"qa\" or \"prod\"."
  }
}

# ecofolk#1169: the migrate job's identity. Created locally, never here; null (the default) creates no DB user.
variable "migrate_service_account_email" {
  type        = string
  default     = null
  description = "Email of the migrate job's service account. When set, it becomes a keyless Cloud SQL IAM database user (CLOUD_IAM_SERVICE_ACCOUNT, no password). Created locally, never here."

  validation {
    condition     = var.migrate_service_account_email == null || can(regex("^[^@\\s]+@[a-z0-9-]+\\.iam\\.gserviceaccount\\.com$", var.migrate_service_account_email))
    error_message = "migrate_service_account_email must be null or a service account email (<id>@<project>.iam.gserviceaccount.com)."
  }
}

# ecofolk-infra#299 (homeass#6739 audit): no maintenance, and so no minor-version patch, in this window. The
# provider's end_date is the date BEFORE which maintenance will not take place, so it is exclusive: maintenance
# can run again on end_date itself, at the maintenance window's hour. Cloud SQL allows at most 90 days.
variable "deny_maintenance_period" {
  type = object({
    start_date = string
    end_date   = string
    time       = optional(string, "00:00:00")
  })
  default     = null
  description = "A window with no maintenance: start_date and end_date as yyyy-mm-dd (end_date exclusive), time as hh:mm:ss UTC. null declares none."

  validation {
    condition = var.deny_maintenance_period == null || (
      can(regex("^\\d{4}-\\d{2}-\\d{2}$", var.deny_maintenance_period.start_date))
      && can(regex("^\\d{4}-\\d{2}-\\d{2}$", var.deny_maintenance_period.end_date))
      && try(timecmp("${var.deny_maintenance_period.start_date}T00:00:00Z", "${var.deny_maintenance_period.end_date}T00:00:00Z") < 0, false)
    )
    error_message = "deny_maintenance_period needs start_date and end_date as yyyy-mm-dd, with start_date before end_date."
  }
}
