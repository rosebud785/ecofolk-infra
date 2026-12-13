#!/usr/bin/env bash
# ecofolk#1417 (the smoke's image check) and the sha input check in .github/workflows/deploy-app.yml.
# Each block is read OUT OF the committed workflow and run as written, with known-wrong inputs. No network, no gcloud,
# no secret.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
wf="$root/.github/workflows/deploy-app.yml"
py="$root/scripts/tests/deploy_app_workflow.py"
work="$(mktemp -d)"
fail=0

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

step() { python3 -I "$py" step "$wf" "$1" "$2"; }

# --- deploy without a sha is refused, exactly as today -------------------------------------------------------------
step resolve 'Validate inputs' > "$work/resolve-validate.sh" || { echo "no resolve Validate step"; exit 1; }
rc=0
out="$(env -i PATH="$PATH" ENV_NAME=dev SHA='' PROJECT=p REGION=r GCP_WIF_PROVIDER=w GCP_DEPLOY_SA=s READ_TOKEN=t bash -e "$work/resolve-validate.sh" 2>&1)" || rc=$?
if [ "$rc" = 1 ] && [[ "$out" == *'sha must be 40 lowercase hex'* ]]; then ok deploy_without_sha_is_refused; else bad "deploy_without_sha_is_refused (rc=$rc): $out"; fi
rc=0
out="$(env -i PATH="$PATH" ENV_NAME=dev SHA="$(printf 'a%.0s' $(seq 1 40))" PROJECT=p REGION=r GCP_WIF_PROVIDER=w GCP_DEPLOY_SA=s READ_TOKEN=t bash -e "$work/resolve-validate.sh" 2>&1)" || rc=$?
if [ "$rc" = 0 ]; then ok deploy_with_a_sha_still_passes; else bad "deploy_with_a_sha_still_passes (rc=$rc): $out"; fi

# --- prod (ecofolk-infra#220): its own hosting site, and a web config for the project being deployed ----------------
sha40="$(printf 'a%.0s' $(seq 1 40))"
validate_prod() { env -i PATH="$PATH" ENV_NAME=prod SHA="$sha40" PROJECT=p REGION=r GCP_WIF_PROVIDER=w GCP_DEPLOY_SA=s READ_TOKEN=t HOSTING_SITE="$1" bash -e "$work/resolve-validate.sh" 2>&1; }
rc=0; out="$(validate_prod '')" || rc=$?
if [ "$rc" = 1 ] && [[ "$out" == *HOSTING_SITE* ]]; then ok prod_without_a_hosting_site_is_refused; else bad "prod_without_a_hosting_site_is_refused (rc=$rc): $out"; fi
rc=0; out="$(validate_prod prod-web)" || rc=$?
if [ "$rc" = 0 ]; then ok prod_with_a_hosting_site_passes_validation; else bad "prod_with_a_hosting_site_passes_validation (rc=$rc): $out"; fi

step resolve 'Resolve the web build config' | sed -n '/# site-check:begin/,/# site-check:end/p' > "$work/site.sh"
[ -s "$work/site.sh" ] || { echo "no site-check block in the resolve config step"; exit 1; }
site_case() { # <name> <env> <vite project> <HOSTING_SITE> <want rc> <want text>
  local r=0 o
  o="$(env -i PATH="$PATH" ENV_NAME="$2" VITE_FIREBASE_PROJECT_ID="$3" PROJECT=proj-prod HOSTING_SITE="$4" SITE=dev-web envfile=f \
    bash -ec 'die() { echo "REFUSED: $*"; exit 1; }; source "$1"; echo "site=$SITE"' _ "$work/site.sh" 2>&1)" || r=$?
  if [ "$r" = "$5" ] && [[ "$o" == *"$6"* ]]; then ok "$1"; else bad "$1 (rc=$r): $o"; fi
}
site_case dev_keeps_the_firebase_json_site     dev  anything  ''       0 'site=dev-web'
site_case prod_uses_its_own_site               prod proj-prod prod-web 0 'site=prod-web'
site_case prod_with_devs_site_is_refused       prod proj-prod dev-web  1 "dev's"
site_case prod_with_devs_web_project_is_refused prod proj-dev prod-web 1 'is not GCP_PROJECT_ID'
site_case a_site_with_a_slash_is_refused       prod proj-prod 'a/b'    1 'plain site id'

# --- the smoke's image check (ecofolk#1417): its block is read out of the Smoke step -------------------------------
step deploy 'Smoke' | sed -n '/# digest-check:begin/,/# digest-check:end/p' > "$work/digest.sh"
[ -s "$work/digest.sh" ] || { echo "no digest-check block in the Smoke step"; exit 1; }

D="sha256:$(printf '1%.0s' $(seq 1 64))"       # the pushed digest
AMD="sha256:$(printf '2%.0s' $(seq 1 64))"     # the index's linux/amd64 child
ATT="sha256:$(printf '3%.0s' $(seq 1 64))"     # its attestation child (unknown/unknown)
AMD2="sha256:$(printf '4%.0s' $(seq 1 64))"
OTHER="sha256:$(printf '5%.0s' $(seq 1 64))"
REPO='europe-docker.pkg.dev/p/ecofolk/api@'

printf '{"mediaType":"application/vnd.oci.image.manifest.v1+json","config":{"digest":"%s"}}' "$OTHER" > "$work/single.json"
printf '{"mediaType":"application/vnd.oci.image.index.v1+json","manifests":[{"digest":"%s","platform":{"os":"linux","architecture":"amd64"}},{"digest":"%s","platform":{"os":"unknown","architecture":"unknown"}}]}' "$AMD" "$ATT" > "$work/index.json"
printf '{"mediaType":"application/vnd.oci.image.index.v1+json","manifests":[{"digest":"%s","platform":{"os":"linux","architecture":"amd64"}},{"digest":"%s","platform":{"os":"linux","architecture":"amd64"}}]}' "$AMD" "$AMD2" > "$work/two-amd64.json"
printf '{"mediaType":"application/vnd.oci.image.index.v1+json","manifests":[{"digest":"%s","platform":{"os":"unknown","architecture":"unknown"}}]}' "$ATT" > "$work/no-amd64.json"
printf '{"mediaType":"application/vnd.docker.distribution.manifest.list.v2+json","manifests":[{"digest":"%s","platform":{"os":"linux","architecture":"amd64"}}]}' "$AMD" > "$work/docker-list.json"

digest_case() { # <name> <script> <rev> <manifest file> <want rc> <substring of WHY>
  local r=0 got
  got="$(bash -c 'source "$1"; digest_ok "$2" "$3" "$4"; r=$?; echo "$WHY"; exit $r' _ "$2" "$3" "$D" "$work/$4")" || r=$?
  if [ "$r" = "$5" ] && [[ "$got" == *"$6"* ]]; then ok "$1"; else bad "$1 (rc=$r, wanted $5 with '$6'): $got"; fi
}
digest_case single_manifest_matching_passes        "$work/digest.sh" "$REPO$D"   single.json   0 'matches the pushed digest'
digest_case single_manifest_other_digest_fails     "$work/digest.sh" "$REPO$AMD" single.json   1 'single manifest'
digest_case index_amd64_child_matching_passes      "$work/digest.sh" "$REPO$AMD" index.json    0 "linux/amd64 child"
digest_case docker_manifest_list_child_passes      "$work/digest.sh" "$REPO$AMD" docker-list.json 0 "linux/amd64 child"
digest_case index_amd64_child_differs_fails        "$work/digest.sh" "$REPO$OTHER" index.json  1 "expected '$AMD'"
digest_case index_attestation_child_fails          "$work/digest.sh" "$REPO$ATT" index.json    1 "not its linux/amd64 child"
digest_case index_with_two_amd64_children_fails    "$work/digest.sh" "$REPO$AMD" two-amd64.json 1 '2 linux/amd64 children'
digest_case index_with_no_amd64_child_fails        "$work/digest.sh" "$REPO$ATT" no-amd64.json 1 '0 linux/amd64 children'
digest_case empty_revision_digest_fails            "$work/digest.sh" ""          index.json    1 'not its linux/amd64 child'
digest_case index_pushed_digest_itself_still_passes "$work/digest.sh" "$REPO$D"  index.json    0 'matches the pushed digest'

# Known-wrong control: an image check that accepts any revision digest for an index must be caught by the "differs" case.
sed -e 's/case "\$rev" in \*"\$kids")/case "$rev" in *)/' "$work/digest.sh" > "$work/digest-mutant.sh"
if cmp -s "$work/digest.sh" "$work/digest-mutant.sh"; then bad "digest mutant: the sed did not change the block"; else
  r=0; bash -c 'source "$1"; digest_ok "$2" "$3" "$4"' _ "$work/digest-mutant.sh" "$REPO$OTHER" "$D" "$work/index.json" >/dev/null 2>&1 || r=$?
  if [ "$r" = 0 ]; then ok mutant_caught_any_child_accepted; else bad "digest mutant was NOT caught (it still refuses the differing child)"; fi
fi

# --- ecofolk-infra#218: the invite job is UPDATED to the pushed image and NEVER executed -----------------------------
# A deploy has no address list to give, so any `jobs execute` on INVITE_JOB would be a run with nothing to do (or, worse,
# with the job's stored configuration). Update only.
step deploy 'Point the invite job' > "$work/invite.sh" || { echo "no deploy 'Point the invite job' step"; exit 1; }
# Every step of the deploy job, not just this one: nothing may execute INVITE_JOB.
python3 -I - "$wf" > "$work/deploy-runs.txt" <<'PYEOF'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
for s in doc["jobs"]["deploy"]["steps"]:
    if "run" in s:
        print(s["run"])
PYEOF
# The guard works on LOGICAL lines (backslash continuations joined), so `jobs execute \` + a next line cannot hide. Every
# logical line that names the job (INVITE_JOB or the literal ecofolk-invite) must be EXACTLY the update command (flags
# and all, so `--execute-now` on it is a mismatch) or an echo, and must contain no `execute` / `--wait` (which implies
# execution). Prints the offending lines; rc 1 if any.
invite_guard() { # <file with the deploy job's run blocks>
  local want='gcloud run jobs update "$INVITE_JOB" --image "$IMAGE@$DIGEST" --region "$REGION" --project "$PROJECT" --quiet ||'
  local bad_lines=0 line seen=0
  while IFS= read -r line; do
    seen=$((seen + 1))
    line="$(printf '%s' "$line" | tr -s '[:space:]' ' ')"; line="${line# }"
    if printf '%s\n' "$line" | grep -Eiq 'execute([^d]|$)|--wait'; then echo "EXECUTES: $line"; bad_lines=1; continue; fi
    case "$line" in
      "$want"*) ;;
      'echo '*) ;;
      *) echo "UNEXPECTED: $line"; bad_lines=1 ;;
    esac
  done < <(awk '{ if (sub(/\\$/, "")) { buf = buf $0; next } print buf $0; buf = "" } END { if (buf != "") print buf }' "$1" | grep -E 'INVITE_JOB|ecofolk-invite')
  # Positive control: a guard that saw no invite line proves nothing (a broken join or grep would read as green).
  [ "$seen" -gt 0 ] || { echo "NO INVITE LINE SEEN"; return 1; }
  return "$bad_lines"
}
r=0; invite_guard "$work/deploy-runs.txt" > "$work/guard-out.txt" || r=$?
if [ "$r" = 0 ] && [ -s "$work/guard-out.txt" ]; then bad "invite guard printed on a clean workflow: $(cat "$work/guard-out.txt")"; fi
if [ "$r" = 0 ] && grep -q 'gcloud run jobs update "\$INVITE_JOB" --image "\$IMAGE@\$DIGEST"' "$work/deploy-runs.txt"; then ok invite_job_is_updated_to_the_pushed_digest_and_never_executed; else bad "invite_job_update_only (rc=$r): $(cat "$work/guard-out.txt")"; fi
# Known-wrong fixtures, each made from the real run blocks: every one must go RED.
guard_mutant() { # <name> <sed script applied to the real run blocks, or APPEND:<text>>
  local f="$work/guard-$1.txt" r=0
  case "$2" in
    APPEND:*) { cat "$work/deploy-runs.txt"; printf '%s\n' "${2#APPEND:}"; } > "$f" ;;
    *) sed -e "$2" "$work/deploy-runs.txt" > "$f" ;;
  esac
  if cmp -s "$f" "$work/deploy-runs.txt"; then bad "guard mutant $1: the edit changed nothing"; return; fi
  invite_guard "$f" >/dev/null 2>&1 || r=$?
  if [ "$r" = 1 ]; then ok "mutant_caught_$1"; else bad "guard mutant $1 was NOT caught"; fi
}
guard_mutant execute_via_variable   'APPEND:gcloud run jobs execute "$INVITE_JOB" --region "$REGION"'
guard_mutant execute_now_flag       's/--project "\$PROJECT" --quiet \\$/--project "$PROJECT" --execute-now --quiet \\/'
guard_mutant wait_flag              's/--project "\$PROJECT" --quiet \\$/--project "$PROJECT" --wait --quiet \\/'
guard_mutant execute_literal_name   'APPEND:gcloud run jobs execute ecofolk-invite --region "$REGION"'
guard_mutant execute_continued_line 'APPEND:gcloud run jobs execute \
  "$INVITE_JOB" --region "$REGION"'
guard_mutant update_reads_other_job 's/gcloud run jobs update "\$INVITE_JOB" --image/gcloud run jobs update "$INVITE_JOB" --args=x --image/'
# The loop's `jobs execute "$job"` must still only walk the check-config and migrate jobs.
if grep -q 'for job in "\$CHECK_JOB" "\$MIGRATE_JOB"; do' "$work/deploy-runs.txt"; then ok execute_loop_is_still_check_and_migrate_only; else bad "execute_loop_is_still_check_and_migrate_only"; fi
# A failed update says the API deploy already happened.
mkdir -p "$work/fakebin"; printf '#!/bin/sh\nexit 1\n' > "$work/fakebin/gcloud"; chmod +x "$work/fakebin/gcloud"
r=0; o="$(env -i PATH="$work/fakebin:$PATH" INVITE_JOB=ecofolk-invite IMAGE=i DIGEST=sha256:x REGION=r PROJECT=p bash -e "$work/invite.sh" 2>&1)" || r=$?
if [ "$r" = 1 ] && [[ "$o" == *'DONE'* && "$o" == *'previous image'* ]]; then ok invite_update_failure_says_the_deploy_already_happened; else bad "invite_update_failure_says_the_deploy_already_happened (rc=$r): $o"; fi

if [ "$fail" != 0 ]; then echo "test_deploy_app_tasks: FAILED (scratch left in $work)"; exit 1; fi
echo "all cases passed"
