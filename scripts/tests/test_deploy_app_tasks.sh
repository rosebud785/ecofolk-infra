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
  # `::add-mask::<value>` is a runner command, consumed by the runner and never shown in the log, so it is not output.
  out="$(printf '%s\n' "$out" | grep -v '^::add-mask::' || true)"
}
expect() { # <name> <script> <env> <task> <tag> <addr> <want rc> <substring of the output>
  run_validate "$2" "$3" "$4" "$5" "$6"
  if [ "$rc" = "$7" ] && [[ "$out" == *"$8"* ]]; then ok "$1"; else bad "$1 (rc=$rc, wanted $7 with '$8'): $out"; fi
  if [ -n "$6" ] && [[ "$out" == *"$6"* ]]; then bad "$1 printed the address: $out"; fi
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

# a refusal never names the address (the failing cases above printed no address; this pins it for the shape check)
run_validate "$work/validate-add.sh" dev invite-add a-tag 'not an address'
case "$out" in *'not an address'*) bad "malformed address was echoed: $out" ;; *) ok malformed_address_is_not_echoed ;; esac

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
mutant service_account_flag     's|--command=node "--args=/app/packages/db/dist/cli/invite.js,count"|--service-account=x@y.z &|'
mutant resolve_runs_for_invites 's|inputs.env == '"'"'dev'"'"' \&\& inputs.task == '"'"'deploy'"'"'$|inputs.env == '"'"'dev'"'"'|'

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
