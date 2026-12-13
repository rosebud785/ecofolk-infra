#!/usr/bin/env bash
# ecofolk-infra#256: both run blocks of .github/workflows/wif-probe.yml, read OUT OF the committed workflow and run as
# written against a stub curl. No network, no gcloud, no secret. A probe that passes on the wrong answer proves
# nothing, so most cases here are answers it must FAIL on.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
wf="$root/.github/workflows/wif-probe.yml"
py="$root/scripts/tests/deploy_app_workflow.py"
work="$(mktemp -d)"
# Fixture account addresses are put together at run time, so the secret scan sees no literal address.
dom="iam.gserviceaccount.com"
fail=0

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

python3 -I "$py" step "$wf" probe Control > "$work/control.sh" || { echo "no Control step"; exit 1; }
python3 -I "$py" step "$wf" probe Probe > "$work/probe.sh" || { echo "no Probe step"; exit 1; }

mkdir "$work/bin"
cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
# Answers by URL from $CASE/<name>: line 1 the HTTP code (or "neterr"), the rest the body.
out="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift ;;
    http*) url="$1" ;;
  esac
  shift
done
case "$url" in
  *gh.invalid*) n=oidc ;;
  https://sts.googleapis.com/v1/token) n=sts ;;
  */serviceAccounts/ecofolk-deploy@"proj.$SA_DOMAIN":generateAccessToken) n=deploy ;;
  */serviceAccounts/tf-apply@"proj.$SA_DOMAIN":generateAccessToken) n=apply ;;
  *) echo "stub: unexpected url $url" >&2; exit 2 ;;
esac
echo "$n" >> "$CASE/calls"
code="$(head -n1 "$CASE/$n")"
[ "$code" != neterr ] || exit 7
tail -n +2 "$CASE/$n" > "$out"
printf '%s' "$code"
STUB
chmod +x "$work/bin/curl"

denied='{"error":{"code":403,"status":"PERMISSION_DENIED","message":"denied (or it may not exist)","details":[{"reason":"IAM_PERMISSION_DENIED","metadata":{"permission":"iam.serviceAccounts.getAccessToken"}}]}}'

new_case() { # a fresh case dir holding the all-good answers
  CASE="$work/$1"; mkdir "$CASE"
  printf '200\n{"value":"JWT-SECRET"}\n' > "$CASE/oidc"
  printf '200\n{"access_token":"FED-SECRET"}\n' > "$CASE/sts"
  printf '403\n%s\n' "$denied" > "$CASE/deploy"
  printf '403\n%s\n' "$denied" > "$CASE/apply"
  : > "$CASE/calls"
}

run() { # [VAR=value ...]: both steps in order, as Actions runs them (the second only if the first passed)
  local e=(env -i PATH="$work/bin:$PATH" CASE="$CASE" RUNNER_TEMP="$CASE" GCP_PROJECT_ID=proj
           GCP_WIF_PROVIDER=projects/1/locations/global/workloadIdentityPools/p/providers/q
           SA_DOMAIN="$dom" GCP_DEPLOY_SA="ecofolk-deploy@proj.$dom" GCP_APPLY_SA="tf-apply@proj.$dom"
           ACTIONS_ID_TOKEN_REQUEST_URL='https://gh.invalid/t?v=1' ACTIONS_ID_TOKEN_REQUEST_TOKEN=REQ-SECRET "$@")
  rc=0
  out="$("${e[@]}" bash -eo pipefail "$work/control.sh" 2>&1 && "${e[@]}" bash -eo pipefail "$work/probe.sh" 2>&1)" || rc=$?
  # Tokens may appear only on their ::add-mask:: lines, which Actions consumes.
  shown="$(printf '%s\n' "$out" | grep -v '^::add-mask::')"
  case "$shown" in *-SECRET*) bad "$(basename "$CASE"): a token was printed" ;; esac
}

expect() { # <want rc> <want text>
  local n; n="$(basename "$CASE")"
  if [ "$rc" = "$1" ] && [[ "$out" == *"$2"* ]]; then ok "$n"; else bad "$n (rc=$rc): $out"; fi
}

new_case both_refused_passes; run; expect 0 'ok: tf-apply refused'
[ "$(tr '\n' ' ' < "$CASE/calls")" = "oidc sts deploy apply " ] && ok control_runs_before_the_probes || bad "call order: $(tr '\n' ' ' < "$CASE/calls")"

new_case deploy_granted_fails; printf '200\n{"accessToken":"SA-SECRET"}\n' > "$CASE/deploy"; run; expect 1 'ecofolk-deploy: TOKEN GRANTED'
grep -qx apply "$CASE/calls" && ok a_failed_first_probe_still_runs_the_second || bad "tf-apply was not probed"

new_case apply_granted_fails; printf '200\n{"accessToken":"SA-SECRET"}\n' > "$CASE/apply"; run; expect 1 'tf-apply: TOKEN GRANTED'
# Checked on the LAST probe, so no later answer overwrites the file. Every file but the stub's own answer is searched.
kept="$(grep -rl --exclude=apply SA-SECRET "$CASE")"
[ -z "$kept" ] && ok granted_token_is_not_kept || bad "a granted token stayed on disk: $kept"
new_case unknown_account_is_not_a_refusal; printf '404\n{"error":{"status":"NOT_FOUND"}}\n' > "$CASE/deploy"; run; expect 1 'HTTP 404 NOT_FOUND: not the trust'
new_case disabled_api_is_not_a_refusal; printf '403\n{"error":{"status":"PERMISSION_DENIED","details":[{"reason":"SERVICE_DISABLED"}]}}\n' > "$CASE/apply"; run; expect 1 'SERVICE_DISABLED: not the trust'
new_case bare_403_is_not_a_refusal; printf '403\n{"error":{"status":"PERMISSION_DENIED"}}\n' > "$CASE/deploy"; run; expect 1 'not the trust'
new_case another_permission_is_not_a_refusal; printf '403\n%s\n' "${denied/getAccessToken/signBlob}" > "$CASE/deploy"; run; expect 1 'not the trust'
new_case unreadable_body_is_not_a_refusal; printf '403\n<html>\n' > "$CASE/deploy"; run; expect 1 'no readable reason'
new_case probe_network_error_is_not_a_refusal; echo neterr > "$CASE/apply"; run; expect 1 'could not reach Google'
new_case control_sts_refused_fails; printf '400\n{"error":"invalid_grant"}\n' > "$CASE/sts"; run; expect 1 'control failed'
grep -qxE 'deploy|apply' "$CASE/calls" && bad "probed without a working control" || ok no_probe_without_the_control
new_case control_network_error_fails; echo neterr > "$CASE/sts"; run; expect 1 'could not reach Google STS'
new_case github_token_refused_fails; printf '401\n{}\n' > "$CASE/oidc"; run; expect 1 'token endpoint answered HTTP 401'
new_case missing_variable_fails; run GCP_APPLY_SA=; expect 1 'GCP_APPLY_SA is not set'
new_case wrong_account_name_fails; run GCP_DEPLOY_SA="ecofolk-deplyo@proj.$dom"; expect 1 'is not ecofolk-deploy'
new_case account_in_another_project_fails; run GCP_APPLY_SA="tf-apply@other.$dom"; expect 1 'is not tf-apply'

if [ "$fail" = 0 ]; then echo "all wif-probe cases passed"; fi
exit "$fail"
