variable "project_id" {
  type        = string
  description = "GCP project id whose Firebase Auth / Identity Platform config this manages."
}

variable "web_host" {
  type        = string
  default     = null
  description = "Bare hostname of the environment's web app (no scheme, no path). Added to the default authorized_domains."

  validation {
    condition     = var.web_host == null || can(regex("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$", var.web_host))
    error_message = "web_host must be a bare lowercase hostname, e.g. app.example.com (no scheme, port or path)."
  }
}

# ecofolk-infra#221 (Architect, 2026-12-11): OFF unless a caller says otherwise, and no environment does. The API refuses
# these tokens anyway (ecofolk#1426 §B), but with this on, accounts:signUp stays open to anyone with the web API key.
variable "email_password_enabled" {
  type        = bool
  default     = false
  description = "Whether email and password sign-in is enabled on the project. Default false: the identity model is the OAuth providers (ecofolk#1426 §D), and an enabled project accepts sign-ups from anyone holding the public web API key."
}

# null means the spec default: ["localhost", var.web_host].
variable "authorized_domains" {
  type        = list(string)
  default     = null
  description = "Domains allowed for auth redirects and email action links. Default (null): localhost plus var.web_host."

  validation {
    condition     = alltrue([for d in var.authorized_domains == null ? [] : var.authorized_domains : can(regex("^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$", d))])
    error_message = "every authorized domain must be a bare lowercase hostname (no scheme, port or path)."
  }
}
