# Security policy

## Reporting a vulnerability

Report it **privately**, through GitHub's **Report a vulnerability** button on this repository's
**Security** tab (private vulnerability reporting). **Never report a vulnerability in a public issue,
a pull request or a comment.**

If the button isn't there, private reporting hasn't been turned on yet. Don't fall back to a public
issue: open one that says only that you need a private way to report a security problem, with no detail
about the problem, and a maintainer will arrange one.

## This repository is public

Issues, pull requests, workflow run logs and artifacts here are all public, and may be cached or cloned
the moment they are posted. Secrets are never in this repository (see [CONTRIBUTING.md](CONTRIBUTING.md)),
so a report should never need one either: don't paste a key, token, password, tfvars value, state file
or project number into a report. Describe where it is instead.

If you find a secret that is already in this repository or its history, report it privately as above.
Treat the value as exposed the moment it was pushed: it needs rotating before any history is rewritten.

## What is in scope

This repository's Terraform (`environments/`, `modules/`), its GitHub Actions workflows
(`.github/workflows/`), its policy guards (`policy/`: cost, IAM and secrets), and its scripts (`scripts/`,
`tools/`, `load/`).

A problem in the EcoFolk app or website (ecofolk.org) can also be reported here, privately, the same
way, until the app has its own public repository.

## What to expect

Private reports are read, and we reply in the report when we can. This is a small project, so there is
no response-time guarantee.
