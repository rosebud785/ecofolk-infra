#!/usr/bin/env bash
# ecofolk-infra#304: the image build in .github/workflows/deploy-app.yml retries a registry 429, and nothing else.
# The retry block is read OUT OF the committed workflow and run as written, against a stub `docker` on PATH. No network,
# no docker, no gcloud, no secret.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
wf="$root/.github/workflows/deploy-app.yml"
py="$root/scripts/tests/deploy_app_workflow.py"
work="$(mktemp -d)"
fail=0

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

python3 -I "$py" step "$wf" deploy 'Build the API image' | sed -n '/# retry:begin/,/# retry:end/p' > "$work/retry.sh"
[ -s "$work/retry.sh" ] || { echo "no retry block in the Build the API image step"; exit 1; }

mkdir -p "$work/bin"
cat > "$work/bin/docker" <<'STUB'
#!/usr/bin/env bash
# STUB_MODE: ok | 429x2 (429 twice, then ok) | 429always | pullfail (GET failure, always) | get404 (same, a 404) | other (an npm error) | hash (no pull failure, but "429" inside a hash)
n=$(( $(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$STUB_COUNT"
echo "$*" >> "$STUB_ARGS"
case "$STUB_MODE" in
  ok) echo "#1 DONE"; exit 0 ;;
  429x2) if [ "$n" -le 2 ]; then echo "ERROR: failed to resolve source metadata for public.ecr.aws/docker/library/node:22-slim: unexpected status from HEAD request: 429 Too Many Requests" >&2; exit 1; fi; echo "#1 DONE"; exit 0 ;;
  429always) echo "toomanyrequests: Rate exceeded" >&2; exit 1 ;;
  pullfail) echo "failed to copy: httpReadSeeker: unexpected status from GET request to https://public.ecr.aws/v2/x: 503 Service Unavailable" >&2; exit 1 ;;
  get404) echo "failed to copy: httpReadSeeker: unexpected status from GET request to https://public.ecr.aws/v2/y?sig=abc: 404 Not Found" >&2; exit 1 ;;
  other) echo "npm ERR! code ELIFECYCLE" >&2; echo "ERROR: process \"/bin/sh -c npm ci\" did not complete successfully: exit code: 1" >&2; exit 1 ;;
  hash) echo "sha256:ab429cd9 build error TS2304" >&2; exit 1 ;;
esac
STUB
chmod +x "$work/bin/docker"

# run <mode> [waits]: prints "rc=<n> attempts=<n>" then the output
run() {
  local mode="$1" waits="${2:-0 0}" rc=0 out
  : > "$work/count"; : > "$work/args"
  out="$(env -i PATH="$work/bin:$PATH" RUNNER_TEMP="$work" STUB_MODE="$mode" STUB_COUNT="$work/count" STUB_ARGS="$work/args" \
    BUILD_RETRY_WAITS="$waits" SHA=aaaa TREE=bbbb IMAGE=reg/img bash -e "$work/retry.sh" 2>&1)" || rc=$?
  echo "rc=$rc attempts=$(cat "$work/count" 2>/dev/null || echo 0)"
  echo "$out"
}

case_is() { # <name> <mode> <want rc> <want attempts> <want text or ''>
  local res; res="$(run "$2")"
  if [[ "$res" == "rc=$3 attempts=$4"$'\n'* ]] && { [ -z "$5" ] || [[ "$res" == *"$5"* ]]; }; then ok "$1"; else bad "$1: $res"; fi
}

case_is succeeds_first_time_with_no_retry          ok         0 1 ''
case_is two_429s_then_success_takes_3_attempts     429x2      0 3 'retrying in 0s'
case_is toomanyrequests_three_times_stops_at_3     429always  1 3 "all 3 attempts; the last match was 'toomanyrequests'"
case_is a_registry_GET_failure_is_retried          pullfail   1 3 "the last match was 'unexpected status from GET request: 503 Service Unavailable'"
case_is the_last_message_names_a_404_not_a_429   get404     1 3 "the last match was 'unexpected status from GET request: 404 Not Found'"
case_is an_npm_failure_fails_at_once               other      1 1 'not retrying'
case_is a_429_inside_a_hash_does_not_retry         hash       1 1 'not retrying'

# #306: the last message carries the status, not the URL, and does not call a 503 a rate limit
last="$(run pullfail | grep '::error::')"
if [[ "$last" != *https* && "$last" != *'rate limit'* ]]; then ok last_message_has_no_url_and_no_rate_limit_claim; else bad "last_message: $last"; fi

# the build is the same build on every attempt: same flags, no credential, no secret
: > "$work/count"; : > "$work/args"
run 429x2 >/dev/null
if [ "$(sort -u "$work/args" | wc -l | tr -d ' ')" = 1 ] && grep -q -- '--platform linux/amd64 --target runtime' "$work/args" \
  && ! grep -Eq -- '--secret|--ssh|--network|login' "$work/args"; then ok every_attempt_is_the_same_credential_free_build; else bad "every_attempt_is_the_same_credential_free_build: $(cat "$work/args")"; fi

# the default waits are 20 s then 60 s (spec), and a custom wait is honoured
if grep -q 'BUILD_RETRY_WAITS:-20 60' "$work/retry.sh"; then ok default_backoff_is_20s_then_60s; else bad default_backoff_is_20s_then_60s; fi

# the block sits before the auth step, so no credential exists while it pulls
auth_line="$(grep -n 'google-github-actions/auth@' "$wf" | awk -F: '$1 > 400 {print $1; exit}')"
build_line="$(grep -n 'Build the API image' "$wf" | head -1 | cut -d: -f1)"
if [ -n "$build_line" ] && [ -n "$auth_line" ] && [ "$build_line" -lt "$auth_line" ]; then ok build_runs_before_auth; else bad "build_runs_before_auth ($build_line vs $auth_line)"; fi

[ "$fail" = 0 ] && echo "all ok" || exit 1
