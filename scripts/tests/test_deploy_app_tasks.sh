#!/usr/bin/env bash
# ecofolk#1500 (the `task` invite mode) and ecofolk#1417 (the smoke's image check) in .github/workflows/deploy-app.yml.
# Each block is read OUT OF the committed workflow and run as written, with known-wrong inputs. No network, no gcloud,
# no secret: the address is a made-up one and every output is checked not to contain it.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
wf="$root/.github/workflows/deploy-app.yml"
py="$root/scripts/tests/deploy_app_workflow.py"
work="$(mktemp -d)"
fail=0

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

step() { python3 -I "$py" step "$wf" "$1" "$2"; }

# --- the invite jobs' Validate steps -------------------------------------------------------------------------------
ADDR_GOOD='someone.test+x@example.org'
step invite-add 'Validate' > "$work/validate-add.sh" || { echo "no invite-add Validate step"; exit 1; }
step invite-count 'Validate' > "$work/validate-count.sh" || { echo "no invite-count Validate step"; exit 1; }

run_validate() { # <script> <env> <task> <tag> <addr> ; sets rc out
  rc=0
  out="$(env -i PATH="$PATH" ENV_NAME="$2" TASK="$3" TAG="$4" ADDR="$5" PROJECT=p REGION=r \
    GCP_WIF_PROVIDER=w GCP_DEPLOY_SA=s bash -e "$1" 2>&1)" || rc=$?
  out="$(runner_log "$out")"
}
# The runner consumes a line that STARTS with `::add-mask::` (that one physical line, nothing after a newline), so that
# line is not log output; every other line is, and it is public.
runner_log() { printf '%s\n' "$1" | grep -v '^::add-mask::' || true; }
# leaks <address> <text>: true if any line of the text contains any 6+ character substring of any line of the address.
# Checked line by line and by substring, so a PARTIAL leak (one line of a multi-line value, a fragment) is caught; the
# whole value is never what is searched for.
leaks() {
  local addr="$1" text="$2" line i n sub
  while IFS= read -r line; do
    n=${#line}
    for ((i = 0; i + 6 <= n; i++)); do
      sub="${line:i:6}"
      if [[ "$text" == *"$sub"* ]]; then LEAKED="$sub"; return 0; fi
    done
  done <<< "$addr"
  return 1
}
expect() { # <name> <script> <env> <task> <tag> <addr> <want rc> <substring of the output>
  run_validate "$2" "$3" "$4" "$5" "$6"
  if [ "$rc" = "$7" ] && [[ "$out" == *"$8"* ]]; then ok "$1"; else bad "$1 (rc=$rc, wanted $7 with '$8'): $out"; fi
  if [ -n "$6" ] && leaks "$6" "$out"; then bad "$1 printed part of the address ('$LEAKED'): $out"; fi
}

expect add_good_passes                 "$work/validate-add.sh"   dev  invite-add 'andy-second-account-moderation' "$ADDR_GOOD" 0 'ok: invite-add'
expect add_prod_refused                "$work/validate-add.sh"   prod invite-add 'a-tag' "$ADDR_GOOD" 1 'dev only'
expect add_tag_with_comma_refused      "$work/validate-add.sh"   dev  invite-add 'a,b' "$ADDR_GOOD" 1 'tag must match'
expect add_tag_uppercase_refused       "$work/validate-add.sh"   dev  invite-add 'Andy' "$ADDR_GOOD" 1 'tag must match'
expect add_tag_missing_refused         "$work/validate-add.sh"   dev  invite-add '' "$ADDR_GOOD" 1 'tag must match'
expect add_tag_leading_dash_refused    "$work/validate-add.sh"   dev  invite-add '-x' "$ADDR_GOOD" 1 'tag must match'
expect add_tag_65_chars_refused        "$work/validate-add.sh"   dev  invite-add "a$(printf 'b%.0s' $(seq 1 64))" "$ADDR_GOOD" 1 'tag must match'
expect add_address_missing_refused     "$work/validate-add.sh"   dev  invite-add 'a-tag' '' 1 'address secret missing or malformed'
expect add_address_with_comma_refused  "$work/validate-add.sh"   dev  invite-add 'a-tag' 'a@example.org,c@example.org' 1 'address secret missing or malformed'
expect add_address_with_space_refused  "$work/validate-add.sh"   dev  invite-add 'a-tag' 'a b@example.org' 1 'address secret missing or malformed'
expect add_address_no_dot_refused      "$work/validate-add.sh"   dev  invite-add 'a-tag' 'a@localhost' 1 'address secret missing or malformed'
expect add_address_two_at_refused      "$work/validate-add.sh"   dev  invite-add 'a-tag' 'a@b@example.org' 1 'address secret missing or malformed'
expect add_address_newline_refused     "$work/validate-add.sh"   dev  invite-add 'a-tag' "$(printf 'a@example.org\nb@example.org')" 1 'address secret missing or malformed'
expect add_address_leading_dash_refused "$work/validate-add.sh"  dev  invite-add 'a-tag' '-x@example.org' 1 'address secret missing or malformed'
expect count_good_passes               "$work/validate-count.sh" dev  invite-count '' '' 0 'ok: invite-count'
expect count_prod_refused              "$work/validate-count.sh" prod invite-count '' '' 1 'dev only'
expect count_bad_tag_refused           "$work/validate-count.sh" dev  invite-count 'No,pe' '' 1 'tag must match'

# a refusal prints NO part of the value (QA FAIL da5e8aaa: the second line of a two-line secret was printed)
NL_ADDR="$(printf 'firstline.test@example.org\nsecondline.test@example.org\nthirdline.test@example.org')"
expect add_two_line_secret_leaks_nothing "$work/validate-add.sh" dev invite-add 'a-tag' "$NL_ADDR" 1 'address secret missing or malformed'
expect add_malformed_secret_leaks_nothing "$work/validate-add.sh" dev invite-add 'a-tag' 'zqjunk valuex qwxyz!' 1 'address secret missing or malformed'
expect add_trailing_newline_leaks_nothing "$work/validate-add.sh" dev invite-add 'a-tag' "$(printf 'lastline.test@example.org\n\nx@example.org')" 1 'address secret missing or malformed'

# Known-wrong control: mask BEFORE the shape check (the reverted order) must be caught by the two-line case.
subst() { # <file> <old> <new> : literal replacement of the first occurrence, in a copy at $work/<name>; echoes its path
  local text; text="$(cat "$1"; printf x)"; text="${text%x}"
  printf '%s' "${text/"$2"/$3}" > "$work/$4"; echo "$work/$4"
}
mask_line='echo "::add-mask::$ADDR"'
printf '%s\n' "$(grep -vF "$mask_line" "$work/validate-add.sh")" > "$work/validate-mask-first.tmp"
early="$(subst "$work/validate-mask-first.tmp" '[ -n "$ADDR" ] ||' "$mask_line"$'\n''[ -n "$ADDR" ] ||' validate-mask-first.sh)"
if cmp -s "$early" "$work/validate-add.sh"; then bad "mutant mask_before_shape_check: unchanged"; else
  run_validate "$early" dev invite-add a-tag "$NL_ADDR"
  if leaks "$NL_ADDR" "$out"; then ok mutant_caught_mask_before_shape_check; else bad "mutant mask_before_shape_check was NOT caught: $out"; fi
fi

# --- deploy without a sha is refused, exactly as today -------------------------------------------------------------
step resolve 'Validate inputs' > "$work/resolve-validate.sh" || { echo "no resolve Validate step"; exit 1; }
rc=0
out="$(env -i PATH="$PATH" ENV_NAME=dev SHA='' PROJECT=p REGION=r GCP_WIF_PROVIDER=w GCP_DEPLOY_SA=s READ_TOKEN=t bash -e "$work/resolve-validate.sh" 2>&1)" || rc=$?
if [ "$rc" = 1 ] && [[ "$out" == *'sha must be 40 lowercase hex'* ]]; then ok deploy_without_sha_is_refused; else bad "deploy_without_sha_is_refused (rc=$rc): $out"; fi
rc=0
out="$(env -i PATH="$PATH" ENV_NAME=dev SHA="$(printf 'a%.0s' $(seq 1 40))" PROJECT=p REGION=r GCP_WIF_PROVIDER=w GCP_DEPLOY_SA=s READ_TOKEN=t bash -e "$work/resolve-validate.sh" 2>&1)" || rc=$?
if [ "$rc" = 0 ]; then ok deploy_with_a_sha_still_passes; else bad "deploy_with_a_sha_still_passes (rc=$rc): $out"; fi

# --- structure: no address printed, no npm, no checkout, no job/identity flags, the task gates ----------------------
if python3 -I "$py" check "$wf"; then ok structure_rules_hold; else bad structure_rules_hold; fi

mutant() { # <name> <sed expression> : the structure check must FAIL on the mutated copy
  sed -e "$2" "$wf" > "$work/mutant.yml"
  if cmp -s "$wf" "$work/mutant.yml"; then bad "mutant $1: the sed did not change the workflow, so the control proves nothing"; return; fi
  if python3 -I "$py" check "$work/mutant.yml" >/dev/null 2>&1; then bad "mutant $1 was NOT caught"; else ok "mutant_caught_$1"; fi
}
mutant echoes_the_address       's|^\(          ARGS="/app/packages/db/dist/cli/invite.js,add,\)|          echo "$ADDR"\n\1|'
mutant npm_in_invite_count      's|^          err="\$RUNNER_TEMP/execute.err"|          npm ci\n&|'
mutant service_account_flag     's|"--args=/app/packages/db/dist/cli/invite.js,count"|--service-account=x@y.z &|'
mutant command_flag_in_add      's|"--args=\$ARGS"|--command=node &|'
mutant command_flag_in_count    's|"--args=/app/packages/db/dist/cli/invite.js,count"|--command=node &|'
mutant add_prints_stderr        's|^          ARGS="/app/packages/db/dist/cli/invite.js,add,.*|&\n          cat "$err"|'
mutant resolve_runs_for_invites 's|inputs.env == '"'"'dev'"'"' \&\& inputs.task == '"'"'deploy'"'"'$|inputs.env == '"'"'dev'"'"'|'

# --- behaviour of invite-add's "Run the invite CLI" step (Architect, c7466476233; his mutant B survived a grep) --------
# The step is run exactly as committed against a stub gcloud. Nothing it prints, on success or failure, may contain the
# address or any 6+ character piece of it. The stub is deliberately hostile: it echoes its whole argv, which carries the
# address, to stderr, so a step that surfaces gcloud's stderr (or its own ARGS, or a trace) leaks it.
step invite-add 'Run the invite CLI' > "$work/run-add.sh" || { echo "no invite-add Run step"; exit 1; }
mkdir "$work/stubbin" "$work/runtmp"
cat > "$work/stubbin/gcloud" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$STUB_ARGV"
if [ "${STUB_MODE:-ok}" = ok ]; then
  echo "ecofolk-migrate-abc12"
  echo "stub gcloud stderr: $*" >&2
  exit 0
fi
echo "ERROR: (gcloud.run.jobs.execute) Execution [ecofolk-migrate-xyz99] has failed. args: $*" >&2
exit 1
STUB
chmod +x "$work/stubbin/gcloud"
RUN_ADDR='run.test.person+tag@example.org'

run_step() { # <script> <mode> ; sets rc out argv
  rc=0
  out="$(env -i PATH="$work/stubbin:$PATH" TASK=invite-add TAG=a-tag ADDR="$RUN_ADDR" MIGRATE_JOB=ecofolk-migrate \
    PROJECT=p REGION=r RUNNER_TEMP="$work/runtmp" STUB_ARGV="$work/argv" STUB_MODE="$2" bash -e "$1" 2>&1)" || rc=$?
  out="$(runner_log "$out")"
  argv="$(cat "$work/argv" 2>/dev/null || true)"
}

run_step "$work/run-add.sh" ok
if [ "$rc" = 0 ] && [[ "$out" == *'execution ecofolk-migrate-abc12 succeeded'* ]]; then ok run_step_success_prints_the_execution_name; else bad "run_step_success (rc=$rc): $out"; fi
if leaks "$RUN_ADDR" "$out"; then bad "run_step_success leaked '$LEAKED': $out"; else ok run_step_success_leaks_nothing; fi
# positive control: the address really was handed to gcloud, so the no-leak result above could have failed
if [[ "$argv" == *"--args=/app/packages/db/dist/cli/invite.js,add,$RUN_ADDR,--by,a-tag"* && "$argv" != *--command* ]]; then ok run_step_passes_the_address_to_gcloud; else bad "run_step did not pass the address to gcloud (so the no-leak check proves nothing): $argv"; fi
if [[ "$argv" == *--set-* || "$argv" == *--update-* || "$argv" == *--service-account* ]]; then bad "run_step passed a forbidden flag: $argv"; else ok run_step_passes_no_set_update_or_service_account_flag; fi
run_step "$work/run-add.sh" fail
if [ "$rc" = 1 ] && [[ "$out" == *'ecofolk-migrate-xyz99'* ]]; then ok run_step_failure_names_the_execution; else bad "run_step_failure (rc=$rc): $out"; fi
if leaks "$RUN_ADDR" "$out"; then bad "run_step_failure leaked '$LEAKED': $out"; else ok run_step_failure_leaks_nothing; fi

# Known-wrong controls: each leak, put into the step, must be seen by the check above on at least one path.
step_mutant() { # <name> <old> <new>
  local m; m="$(subst "$work/run-add.sh" "$2" "$3" "run-mutant-$1.sh")"
  if cmp -s "$m" "$work/run-add.sh"; then bad "mutant $1: unchanged, so the control proves nothing"; return; fi
  local caught=1 mode
  for mode in ok fail; do
    run_step "$m" "$mode"
    if leaks "$RUN_ADDR" "$out"; then caught=0; fi
  done
  if [ "$caught" = 0 ]; then ok "mutant_caught_$1"; else bad "mutant $1 was NOT caught"; fi
}
step_mutant args_on_success      'echo "$TASK: execution $EXEC succeeded"' 'echo "$TASK: execution $EXEC succeeded $ARGS"'
step_mutant args_on_failure      'exit 1' 'echo "$ARGS"; exit 1'
step_mutant stderr_on_failure    'exit 1' 'cat "$err"; exit 1'
step_mutant xtrace               'ARGS=' $'set -x\nARGS='

# --- invite-count's "Run the invite CLI" step: a failure prints gcloud's stderr, then the error (c7487721645) --------
step invite-count 'Run the invite CLI' > "$work/run-count.sh" || { echo "no invite-count Run step"; exit 1; }
run_step "$work/run-count.sh" fail
if [ "$rc" = 1 ] && [[ "$out" == *'ERROR: (gcloud.run.jobs.execute)'*'::error::'* ]]; then ok count_failure_prints_stderr_before_the_error; else bad "count_failure_prints_stderr (rc=$rc): $out"; fi
if [[ "$argv" == *'--args=/app/packages/db/dist/cli/invite.js,count'* && "$argv" != *--command* ]]; then ok count_passes_args_and_no_command; else bad "count argv: $argv"; fi
quiet="$(subst "$work/run-count.sh" 'cat "$err"' ':' run-count-quiet.sh)"
run_step "$quiet" fail
if cmp -s "$quiet" "$work/run-count.sh" || [[ "$out" == *'ERROR: (gcloud.run.jobs.execute)'* ]]; then bad "mutant count_swallows_stderr was NOT caught"; else ok mutant_caught_count_swallows_stderr; fi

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

if [ "$fail" != 0 ]; then echo "test_deploy_app_tasks: FAILED (scratch left in $work)"; exit 1; fi
echo "all cases passed"
