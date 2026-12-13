#!/usr/bin/env bash
# ecofolk-infra#255: check-state-sensitive.sh on made-up state, in the shape terraform 1.16.3 with google 5.45.2
# emits for `show -json` (measured: null sensitive attributes are marked too). No terraform, no network.
set -uo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
check="$root/scripts/check-state-sensitive.sh"
allow="$root/scripts/state-sensitive-allowlist.txt"
fail=0

ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; fail=1; }

db='{"address":"module.cloudsql.google_sql_database_instance.postgres","values":{"root_password":null,"server_ca_cert":[{"cert":"MADEUP-CA"}]},"sensitive_values":{"root_password":true,"server_ca_cert":true}}'
user='{"address":"module.cloudsql.google_sql_user.migrate[0]","values":{"name":"u","password":null},"sensitive_values":{"password":true}}'

state() { # <resource json...>: a state with them in one child module
  local IFS=,
  printf '{"format_version":"1.0","values":{"root_module":{"child_modules":[{"resources":[%s]}]}}}' "$*"
}

case_() { # <name> <want rc> <want text> <stdin>
  local rc=0 out
  out="$(printf '%s' "$4" | bash "$check" "$allow" 2>&1)" || rc=$?
  if [ "$rc" = "$2" ] && [[ "$out" == *"$3"* ]]; then ok "$1"; else bad "$1 (rc=$rc): $out"; fi
  # Every made-up value here starts MADEUP: none may ever be printed, whatever the outcome.
  [[ "$out" != *MADEUP* ]] || bad "$1: a value was printed"
}

case_ clean_state_passes 0 'ok (2 resource(s))' "$(state "$db" "$user")"
case_ the_ca_certificate_is_allowed 0 'allowed: module.cloudsql.google_sql_database_instance.postgres server_ca_cert' "$(state "$db")"

leak='{"address":"module.monitoring.google_monitoring_uptime_check_config.api","values":{"http_check":[{"auth_info":[{"password":"MADEUP-PW","username":"u"}]}]},"sensitive_values":{"http_check":[{"auth_info":[{"password":true}]}]}}'
case_ an_unlisted_value_fails 1 'google_monitoring_uptime_check_config.api http_check[].auth_info[].password' "$(state "$db" "$leak")"

key='{"address":"module.auth.google_identity_platform_config.auth","values":{"client":[{"api_key":"MADEUP-KEY","x":"y"}]},"sensitive_values":{"client":[{"api_key":true}]}}'
case_ the_browser_sign_in_key_is_allowed 0 'allowed: module.auth.google_identity_platform_config.auth client[].api_key' "$(state "$db" "$key")"
elsewhere="${key/module.auth./module.other.}"
case_ the_same_key_at_another_address_fails 1 'unexpected sensitive value in state: module.other.google_identity_platform_config.auth client[].api_key' "$(state "$db" "$elsewhere")"

set_pw="${user/\"password\":null/\"password\":\"MADEUP-PW\"}"
case_ a_filled_password_fails 1 'google_sql_user.migrate[0] password' "$(state "$db" "$set_pw")"
case_ an_empty_string_is_not_a_value 0 'ok (1 resource(s))' "$(state "${user/\"password\":null/\"password\":\"\"}")"

other="${db/module.cloudsql./module.other.}"
case_ the_allowlist_is_exact_on_the_address 1 'module.other.google_sql_database_instance.postgres server_ca_cert' "$(state "$other")"

whole='{"address":"a.b","values":{"m":{"k":"MADEUP"}},"sensitive_values":{"m":true}}'
case_ a_whole_map_marked_sensitive_fails 1 'a.b m' "$(state "$whole")"
nested='{"format_version":"1.0","values":{"root_module":{"child_modules":[{"child_modules":[{"resources":[{"address":"module.a.module.b.c.d","values":{"s":"MADEUP"},"sensitive_values":{"s":true}}]}]}]}}}'
case_ a_nested_module_is_read 1 'module.a.module.b.c.d s' "$nested"
top='{"format_version":"1.0","values":{"outputs":{"tok":{"sensitive":true,"value":"MADEUP"},"url":{"sensitive":false,"value":"u"}},"root_module":{"resources":['"$user"']}}}'
case_ a_sensitive_root_output_fails 1 'output tok' "$top"

# --- environment variables are named, so the allowlist can name one (infra#162) ------------------------------------
svc() { # <address> <env values json> <env sensitive_values json>
  printf '{"address":"%s","values":{"template":[{"containers":[{"env":%s}]}]},"sensitive_values":{"template":[{"containers":[{"env":%s}]}]}}' "$1" "$2" "$3"
}
api=module.cloudrun_api.google_cloud_run_v2_service.api
envp='template[].containers[].env'
ca='{"name":"POSTGRES_SSL_CA","value":"MADEUP-CA"}'
plain='{"name":"LOG_LEVEL","value":"info"}'
case_ the_certificate_variable_is_allowed 0 "allowed: $api $envp[POSTGRES_SSL_CA].value" \
  "$(state "$(svc "$api" "[$plain,$ca]" '[{},{"value":true}]')")"
second='{"name":"DB_PASSWORD","value":"MADEUP"}'
case_ a_second_sensitive_variable_fails_by_name 1 "unexpected sensitive value in state: $api $envp[DB_PASSWORD].value" \
  "$(state "$(svc "$api" "[$ca,$second]" '[{"value":true},{"value":true}]')")"
case_ the_certificate_at_an_unlisted_address_fails 1 "module.other.google_cloud_run_v2_service.api $envp[POSTGRES_SSL_CA].value" \
  "$(state "$(svc module.other.google_cloud_run_v2_service.api "[$ca]" '[{"value":true}]')")"
for name in 'postgres_ssl_ca' 'MADEUP-NAME' 'POSTGRES_SSL_CA\n' '1X' ''; do
  odd="$(printf '[{"name":"%s","value":"MADEUP"}]' "$name")"
  case_ "an_odd_name_stays_hidden:$name" 1 "$api $envp[].value" "$(state "$(svc "$api" "$odd" '[{"value":true}]')")"
done
case_ a_sensitive_name_stays_hidden 1 "$api $envp[].value" \
  "$(state "$(svc "$api" '[{"name":"MADEUP_SECRET_NAME","value":"MADEUP"}]' '[{"name":true,"value":true}]')")"
case_ a_whole_sensitive_env_list_fails 1 "unexpected sensitive value in state: $api $envp" \
  "$(state "$(svc "$api" "[$ca]" 'true')")"

# --- the state cannot be read: never a pass ------------------------------------------------------------------------
case_ broken_json_fails 2 'could not read or parse' '{"format_version":"1.0","values":{"root_module":{"MADEUP'
case_ no_input_fails 2 'could not read or parse' ''
case_ an_error_page_fails 2 'could not read or parse' 'Error: MADEUP backend failure'
case_ an_empty_state_fails 2 'could not read or parse' '{"format_version":"1.0"}'
case_ a_state_with_no_resource_fails 2 'holds no resource' '{"format_version":"1.0","values":{"root_module":{}}}'
case_ an_unknown_format_fails 2 'could not read or parse' "$(state "$db" | sed 's/"1\.0"/"2.0"/')"
case_ a_resource_without_sensitive_values_fails 2 'could not read or parse' "$(state '{"address":"a.b","values":{"s":"MADEUP"}}')"
# jq's own message would quote this string; it must not reach the log.
case_ a_shape_mismatch_fails_quietly 2 'could not read or parse' "$(state '{"address":"a.b","values":{"s":"MADEUP"},"sensitive_values":{"s":{"t":true}}}')"

rc=0
out="$(state "$db" | bash "$check" /nonexistent 2>&1)" || rc=$?
if [ "$rc" = 2 ] && [[ "$out" == *'not readable'* ]]; then ok missing_allowlist_fails; else bad "missing_allowlist_fails (rc=$rc): $out"; fi

# --- the workflow runs it from main's checkout, between Init and Plan, through a pipe ------------------------------
wf="$root/.github/workflows/infra-plan.yml"
names="$(grep -nE '^      - name: (Init|Check the state for unexpected sensitive values|Plan)$' "$wf" | sed 's/.*name: //' | tr '\n' ' ')"
if [ "$names" = "Init Check the state for unexpected sensitive values Plan " ]; then ok the_step_sits_between_init_and_plan; else bad "step order: $names"; fi
step="$(python3 -I "$root/scripts/tests/deploy_app_workflow.py" step "$wf" plan 'Check the state')"
want='terraform show -json -no-color 2>/dev/null |
  bash "$GITHUB_WORKSPACE/trusted/scripts/check-state-sensitive.sh" "$GITHUB_WORKSPACE/trusted/scripts/state-sensitive-allowlist.txt"'
if [ "$step" = "$want" ]; then ok the_step_pipes_to_the_trusted_script; else bad "step body: $step"; fi

if [ "$fail" = 0 ]; then echo "all check-state-sensitive cases passed"; fi
exit "$fail"
