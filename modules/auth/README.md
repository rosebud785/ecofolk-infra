# modules/auth — Firebase Auth (Identity Platform) config

ecofolk-infra#20 (BUILD_PLAN §11.4). Manages one project's `google_identity_platform_config`:

- **email + password sign-in off by default** (`var.email_password_enabled`, ecofolk-infra#221, Architect 2026-12-11;
  the identity model is the OAuth providers, ecofolk#1426 §D). With it on, Identity Platform accepts
  `accounts:signUp` from anyone holding the public web API key, even though the API refuses those tokens, so no
  environment sets it and Terraform, not a console toggle, owns the closed door (`password_required` stays true; it
  only matters when enabled);
- **no anonymous sign-in**, and `autodelete_anonymous_users = true`;
- `authorized_domains` from a variable; the default is `localhost` plus `var.web_host`.

Output `auth_domain` is `<project>.firebaseapp.com`, for the web build's Firebase config.

Wired into `environments/dev` only. Prod gets it through C12 (#12) at go-live.

## Sign-in providers

OAuth providers are the sign-in model (email/password is off, above). Each needs a client
secret, and a secret in Terraform ends up in state and inputs, so **no IdP config resource lives in
this repo**. The module's tests fail if one appears.

| Provider | Where the secret lives | Who wires it | Status |
| --- | --- | --- | --- |
| Email / password | no secret | this module | **off** (`var.email_password_enabled`, default false) |
| Google | Secret Manager (OAuth client created in the console) | local session, L-AUTH: IdP config applied from a `local-only/` path or by hand | waiting on L-AUTH |
| Apple | Secret Manager, once the account exists | local session, L-AUTH | waiting on the Apple developer account |
| Facebook | Secret Manager, once the account exists | local session, L-AUTH | waiting on the Facebook developer account |

## Set out of band

- **Email-enumeration protection** (`emailPrivacyConfig.enableImprovedEmailPrivacy`) is not in
  `google_identity_platform_config`'s schema (checked in provider 5.45.2, this repo's lock, and 6.50.0),
  so it is set out of band under ecofolk#786, right after this module's first dev apply.

## Not here

- the custom auth domain (waits on the domain decision, ecofolk#404/#670);
- mapping Firebase UIDs to app users (app code, private repo).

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
| [google_identity_platform_config.auth](https://registry.terraform.io/providers/hashicorp/google/latest/docs/resources/identity_platform_config) | resource |

## Inputs

| Name | Description | Type | Default | Required |
|------|-------------|------|---------|:--------:|
| authorized_domains | Domains allowed for auth redirects and email action links. Default (null): localhost plus var.web_host. | `list(string)` | `null` | no |
| email_password_enabled | Whether email and password sign-in is enabled on the project. Default false: the identity model is the OAuth providers (ecofolk#1426 §D), and an enabled project accepts sign-ups from anyone holding the public web API key. | `bool` | `false` | no |
| project_id | GCP project id whose Firebase Auth / Identity Platform config this manages. | `string` | n/a | yes |
| web_host | Bare hostname of the environment's web app (no scheme, no path). Added to the default authorized_domains. | `string` | `null` | no |

## Outputs

| Name | Description |
|------|-------------|
| auth_domain | The project's Firebase auth domain (<project>.firebaseapp.com), for the web build's Firebase config. |
| authorized_domains | The authorized domains set on the config. |
| email_password_enabled | Whether email and password sign-in is enabled on the config, for environments' tests (ecofolk-infra#221). |
| resource_names | Every resource name this module sets, as <type>/<name> (#13's dev/qa collision test). |
<!-- END_TF_DOCS -->
