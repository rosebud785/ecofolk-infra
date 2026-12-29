# Contributing to ecofolk-infra

This repo is **public**. Nothing in it may hold a secret, and no pull-request path may obtain cloud
credentials (see [README.md](README.md)). Run the checks in README's *Running the checks locally*
before you push.

## The boundary

These hold for every change, by a person or a cloud worker:

- **No credentials.** No service-account keys, secrets, tfvars with values or state files, committed
  or referenced. Secret Manager holds empty containers only.
- **No IAM.** No `google_*_iam_*`, `google_service_account_key`, Workload Identity pools or providers,
  or billing bindings. When a change needs one, leave a `# LOCAL FOLLOW-UP:` comment naming the binding
  and list it in the PR body; a local session adds it.
- **No `id-token`.** No workflow outside the allowlist in `scripts/check-workflows.sh` (`infra-apply.yml`,
  `infra-plan.yml`, `deploy-app.yml` and `wif-probe.yml`) holds `id-token: write`, no workflow uses
  `pull_request_target`, and every `uses:` is pinned to a full commit SHA with a version comment
  (`scripts/check-workflows.sh`).
- **Cloud workers push to `claude/*` branches only**, never to `main`. Changes reach `main` only through
  a reviewed PR, merged locally. Nothing applies from a PR, and a plan runs from `main` only (README: *Plan
  and apply*): `infra-plan.yml` plans a PR's head on request, and a PR otherwise proves itself with the checks:
  `terraform test` with `mock_provider`, policy, lint, region pin.
- **Region:** `northamerica-northeast1` for everything regional (`scripts/check-region-pin.sh`).
- **Docs:** a module change regenerates its README block (`bash scripts/check-tf-docs.sh --fix`).

## How a change lands

1. **Branch and open a pull request.** Cloud workers use a `claude/*` branch; everyone else a short
   branch off `main`. The PR body names the issue it delivers (`Delivers #N`), and lists any local
   follow-up binding the change needs (see *The boundary*).
2. **CI runs on the PR.** The checks are `fmt`, `tf-docs`, `validate`, `tf-test`, `dashboard-json`,
   `tflint`, `region-pin`, `restore-script`, `workflow-guard`, `secret-scan`, `policy`, `trivy` and
   `load-test`. None of them can reach GCP.
3. **A change under `environments/` or `modules/` gets a plan record at its head.** `infra-plan.yml`
   (a manual `workflow_dispatch` on `main`, naming the PR) posts a `plan-record:` comment for the PR's
   head commit, plus a names-only dev plan summary. When the plan has changes, the apply on merge
   refuses without a record for the exact head. A merged PR can never get one afterwards, and any
   further merge of `main` into the branch needs a new one.
4. **QA passes the head.** A QA session posts `QA PASS <head sha>`. After any change to the head, QA
   passes it again, or carries the pass forward when the only change is a merge of `main`.
5. **An Architect stamp, only where it is required.** A change needs `ARCHITECT APPROVED <sha>` when
   either of these holds (Architect, on #200 and #285):
   - it changes a path listed in [CODEOWNERS](CODEOWNERS) (the gate and workflow surface); or
   - it touches, wherever it is, IAM, Workload Identity Federation or service accounts; network or
     firewall; secrets; or anything that can destroy data (deletion protection, backups, a replace on a
     stateful resource). The scope is what the change does, not where it sits: such a change can live in
     any module or environment, and CODEOWNERS cannot list it.

   A schedule or alert change that touches neither needs QA PASS and green CI only. When in doubt, ask
   for a stamp.
6. **Keep the branch up to date with `main`.** Branch protection requires it. Merge `main` into the
   branch; never rebase it (Architect, on #220).
7. **Merge.** The reviewed PR is merged locally with `merge-reviewed-pr.sh`, as one squashed commit on
   `main`. Not during an open Cloud Shell IAM sitting, and not between 22:15 and 04:45 CT (#192).
8. **Dev applies on its own.** A merge that changes `environments/**`, `modules/**` or
   `infra-apply.yml` runs `infra-apply.yml`, which re-plans. If the plan has changes, it refuses
   unless the plan matches the plan record for the merged head.
9. **Prod is never applied by CI.** Andy applies prod from Cloud Shell, as an attended plan reviewed by
   the Deployer and then typed `APPLY`: see [docs/runbook.md §12](docs/runbook.md#12-applying-prod-terraform-ecofolk-infra284).

## Copying anything in from a private repo

Use this checklist whenever a file, or part of one, comes from a private repo into this one. CI's
`secret-scan` job (gitleaks over the full history of what the PR will merge: all of `main` plus every
commit in the PR, not other branches; config in [`.gitleaks.toml`](.gitleaks.toml)) is the backstop,
not the check.

1. **Copy files, never history.** No `git subtree`, no cherry-picks from a private repo, and no
   `git push` of a private branch to this remote. Write or copy the files fresh and commit them here.
2. **Scan before committing.** Run gitleaks locally on exactly what you are adding
   (`gitleaks dir` takes one path, so loop over the files):

   ```bash
   for f in <files you are adding>; do
     gitleaks dir --config .gitleaks.toml --redact --exit-code 1 "$f" || echo "LEAK: $f"
   done
   ```

3. **Not allowed** unless it is deliberately public and the PR body says so:
   - LAN IP addresses or hostnames (private ranges, `*.home.arpa`, `*.local`);
   - host or device names;
   - personal email addresses;
   - GCP project numbers and service-account addresses;
   - tfvars or tfstate values;
   - anything from a `.env` file or a password manager.
4. **Compare against the source, file by file**, and write in the PR body what was removed or
   generalised. "Copied verbatim" is a valid answer only if it is true.
5. **If something slips through: rotate first, rewrite history second.** A public push may already
   be cached or cloned, so treat the value as exposed the moment it is pushed.

## Allowlisting a scanner finding

Only through [`.gitleaksignore`](.gitleaksignore) (finding fingerprints), and every entry carries a
comment saying why. Never loosen a rule in `.gitleaks.toml` to get green. Both files are surface paths
in [CODEOWNERS](CODEOWNERS), so changing them needs `ARCHITECT APPROVED <sha>`.

`.gitleaks.toml`, `.gitleaksignore` and this file are public too: never write a real hostname,
address, email or identifier into them, because naming it there is the leak.
