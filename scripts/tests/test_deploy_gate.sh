#!/usr/bin/env bash
# ecofolk-infra#207: the deploy-app.yml gate, run exactly as committed (its `run:` block is read out of the workflow)
# against a stub `gh` that serves JSON fixtures by URL and applies the gate's own --jq. No network, no token.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"

python3 - "$root/.github/workflows/deploy-app.yml" > "$work/gate.sh" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["resolve"]["steps"]
gate = [s["run"] for s in steps if s.get("name", "").startswith("Gate (")]
assert len(gate) == 1, "expected exactly one Gate step in the resolve job"
sys.stdout.write(gate[0])
PY

mkdir "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
# gh api [--paginate] <url> --jq <expr>. A fixture file holds one JSON document per page; without --paginate only the
# first is served. A missing fixture is a failed read.
[ "$1" = api ] || exit 2
shift
paginate=0
if [ "$1" = --paginate ]; then paginate=1; shift; fi
url="$1"; [ "$2" = --jq ] || exit 2
expr="$3"
f="$FIX/$(printf '%s' "$url" | tr '/?&=.' '_____')"
[ -f "$f" ] || { echo "stub gh: HTTP 403 for $url" >&2; exit 1; }
if [ "$paginate" = 1 ]; then jq -r "$expr" "$f"; else jq -c . "$f" | head -n1 | jq -r "$expr"; fi
STUB
chmod +x "$work/bin/gh"

SHA=1111111111111111111111111111111111111111
HEAD_SHA=2222222222222222222222222222222222222222
R=repos/rosebud785/ecofolk
SCAN='Scan PR body'

fix() { # <url> ; the fixture's pages on stdin
  cat > "$FIX/$(printf '%s' "$1" | tr '/?&=.' '_____')"
}
unfix() { mv "$FIX/$(printf '%s' "$1" | tr '/?&=.' '_____')" "$work/removed.$RANDOM"; }
runs_url="$R/actions/runs?head_sha=$HEAD_SHA&per_page=100"
jobs_url() { echo "$R/actions/runs/$1/jobs?filter=all&per_page=100"; }
required_url="$R/branches/main/protection/required_status_checks"

job() { # <run> <name> <attempt> <conclusion|null>
  local c="\"$4\""; [ "$4" = null ] && c=null
  printf '{"run_id":%s,"name":"%s","run_attempt":%s,"conclusion":%s}' "$1" "$2" "$3" "$c"
}
jobs() { # <run> <job json>... : one page
  local run="$1" IFS=,; shift
  echo "{\"jobs\":[$*]}" | fix "$(jobs_url "$run")"
}

base() { # every required check succeeded: run 10 holds `checks`, run 11 the body scan
  FIX="$work/fix.$1"; mkdir "$FIX"; export FIX
  echo '{"status":"behind"}' | fix "$R/compare/main...$SHA"
  echo "[{\"number\":7,\"merged_at\":\"2026-01-01T00:00:00Z\",\"merge_commit_sha\":\"$SHA\",\"head\":{\"sha\":\"$HEAD_SHA\"}}]" \
    | fix "$R/commits/$SHA/pulls"
  echo "{\"checks\":[{\"context\":\"checks\"},{\"context\":\"$SCAN\"}]}" | fix "$required_url"
  echo '{"workflow_runs":[{"id":10},{"id":11}]}' | fix "$runs_url"
  jobs 10 "$(job 10 checks 1 success)"
  jobs 11 "$(job 11 "$SCAN" 1 success)"
}

fail=0
n=0
run_gate() { # <gate script> ; sets rc and out
  rc=0
  out="$(PATH="$work/bin:$PATH" GH_REPO=rosebud785/ecofolk SHA="$SHA" bash -e "$1" 2>&1)" || rc=$?
}
expect() { # <case> pass|<refusal text>
  run_gate "$work/gate.sh"
  if [ "$2" = pass ]; then
    if [ "$rc" = 0 ] && [[ "$out" == *"gate passed"* ]]; then echo "ok   $1"; else echo "FAIL $1: rc=$rc $out"; fail=1; fi
  else
    if [ "$rc" != 0 ] && [[ "$out" == *"REFUSED: "*"$2"* ]] && [[ "$out" != *"gate passed"* ]]; then echo "ok   $1"; else
      echo "FAIL $1: wanted a refusal with '$2', got rc=$rc $out"; fail=1; fi
  fi
}
new() { n=$((n + 1)); base "$n"; }

new; expect all_success pass

new; jobs 10 "$(job 10 other 1 success)"
expect required_job_missing "required check 'checks' did not run"

new; echo '{"workflow_runs":[]}' | fix "$runs_url"
expect no_runs "required check 'checks' did not run"

new; jobs 10 "$(job 10 checks 1 success)" "$(job 10 checks 2 failure)"
expect latest_attempt_failed_after_success "required check 'checks' on PR #7 is 'failure'"
cp -R "$FIX" "$work/latest-fails"

new; jobs 10 "$(job 10 checks 1 failure)" "$(job 10 checks 2 success)"
expect latest_attempt_succeeded_after_failure pass

new; jobs 10 "$(job 10 checks 2 success)" "$(job 10 checks 10 failure)"
expect attempts_compare_as_numbers "is 'failure'"

new; jobs 10 "$(job 10 checks 1 success)" "$(job 10 checks 2 null)"
expect latest_attempt_not_completed "is 'none'"

new; jobs 10 "$(job 10 checks 1 skipped)"
expect skipped_is_not_success "is 'skipped'"

new; jobs 10 "$(job 10 checks 1 failure)" "$(job 10 checks 1 success)"
expect same_name_twice_in_one_attempt "is 'failure'"

new; jobs 10 "$(job 10 checks 1 success)" "$(job 10 checks 1 failure)"
expect success_then_failure_in_one_attempt "is 'failure'"
cp -R "$FIX" "$work/success-then-failure"

new; echo '{"workflow_runs":[{"id":10},{"id":11},{"id":12}]}' | fix "$runs_url"
jobs 12 "$(job 12 checks 1 failure)"
expect same_name_failed_in_another_run "is 'failure'"

new
{ echo '{"workflow_runs":[{"id":10}]}'; echo '{"workflow_runs":[{"id":11}]}'; } | fix "$runs_url"
expect required_run_on_second_page pass

new
{ echo "{\"jobs\":[$(job 10 checks 1 success)]}"; echo "{\"jobs\":[$(job 10 checks 2 failure)]}"; } | fix "$(jobs_url 10)"
expect later_attempt_on_second_page "is 'failure'"

new; unfix "$runs_url"
expect read_error_runs "could not read the workflow runs"

new; unfix "$(jobs_url 11)"
expect read_error_jobs "could not read the jobs of run 11"

new; unfix "$required_url"
expect read_error_required_checks "could not read main's required status checks"

# Known-wrong control: a gate that ignores the latest-attempt rule (the first attempt seen wins) must be caught by
# latest_attempt_failed_after_success, i.e. it passes the fixture that the real gate refuses.
sed -e 's/if (!(k in n) || \$3 + 0 > n\[k\])/if (!(k in n))/' "$work/gate.sh" > "$work/mutant.sh"
if cmp -s "$work/gate.sh" "$work/mutant.sh"; then
  echo "FAIL mutant: the latest-attempt line was not found, so the control proves nothing"; fail=1
else
  export FIX="$work/latest-fails"
  run_gate "$work/mutant.sh"
  if [ "$rc" = 0 ] && [[ "$out" == *"gate passed"* ]]; then echo "ok   mutant_ignoring_latest_attempt_is_caught"; else
    echo "FAIL mutant: expected the mutant to pass the failing fixture, got rc=$rc $out"; fail=1; fi
fi

# Known-wrong control: a gate that keeps the first result seen within one attempt must be caught by
# success_then_failure_in_one_attempt.
sed -e 's/else if (\$3 + 0 == n\[k\] && \$4 != "success") c\[k\] = \$4 }/}/' "$work/gate.sh" > "$work/mutant2.sh"
if cmp -s "$work/gate.sh" "$work/mutant2.sh"; then
  echo "FAIL mutant: the same-attempt line was not found, so the control proves nothing"; fail=1
else
  export FIX="$work/success-then-failure"
  run_gate "$work/mutant2.sh"
  if [ "$rc" = 0 ] && [[ "$out" == *"gate passed"* ]]; then echo "ok   mutant_keeping_first_result_in_an_attempt_is_caught"; else
    echo "FAIL mutant: expected the mutant to pass the failing fixture, got rc=$rc $out"; fail=1; fi
fi

if [ "$fail" != 0 ]; then echo "test_deploy_gate: FAILED (fixtures left in $work)"; exit 1; fi
echo "all cases passed"
