# Same region pin as modules/project/variables.tf (ef#391).
variable "region" {
  type        = string
  default     = "northamerica-northeast1" # Montréal — do not change (ef#391)
  description = "Region of the workflow, its trigger and the topic's message storage. Must always be northamerica-northeast1 (Montréal), ef#391."

  validation {
    condition     = var.region == "northamerica-northeast1"
    error_message = "region must be \"northamerica-northeast1\" (Montréal) — this is a hard constraint, not a default to change. See ef#391."
  }
}

variable "project_id" {
  type        = string
  description = "GCP project id the switch runs in and acts on. It is never read from a message. No default: every caller states its own project."
}

variable "env" {
  type        = string
  description = "Environment: \"dev\" or \"prod\". qa shares dev's project (#13), and the switch acts on a whole project, so there is no qa copy."

  validation {
    condition     = contains(["dev", "prod"], var.env)
    error_message = "env must be \"dev\" or \"prod\"."
  }
}

# A percentage of the budget amount in the message, not an amount: raising the budget raises the stop point with it.
variable "stop_percent" {
  type        = number
  default     = 80
  description = "The switch stops once the month's actual cost is at or above this percentage of the budget amount carried by the message."

  validation {
    condition     = var.stop_percent > 0 && var.stop_percent <= 100 && floor(var.stop_percent) == var.stop_percent
    error_message = "stop_percent must be a whole number from 1 to 100."
  }
}

variable "api_service_name" {
  type        = string
  description = "Name of the Cloud Run API service the switch sets to zero instances."
}

variable "keep_jobs" {
  type        = list(string)
  description = "Cloud Scheduler job names the switch never pauses (the nightly database export)."

  validation {
    condition     = length(var.keep_jobs) > 0 && alltrue([for j in var.keep_jobs : can(regex("^[A-Za-z0-9_-]+$", j))])
    error_message = "keep_jobs must name at least one job, each a plain job name (no path, no comma)."
  }
}

variable "notification_channels" {
  type        = list(string)
  description = "Existing notification channel resource names for the alerts on a stop or a failed run."
}

# Made by hand, outside this repo. Only its id is named, so the email follows the project.
variable "service_account_id" {
  type        = string
  default     = "ecofolk-spend-stop"
  description = "Account id (the part before @) the workflow and its trigger run as. Made by hand, not here."

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.service_account_id))
    error_message = "service_account_id must be a service account id (6-30 chars: lower-case letters, digits, hyphens)."
  }
}
