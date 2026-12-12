#!/usr/bin/env bash
# check-state-sensitive.sh — ecofolk-infra#255 (Architect ruling on #162, c7655711827). Reads `terraform show -json`
# (of the STATE, no plan file) on stdin and fails on any sensitive value that the allowlist does not name.
#
#   terraform show -json | check-state-sensitive.sh <allowlist>
#
# This repo is public: only resource addresses, attribute paths and environment variables' NAMES are ever printed,
# never a value, and the JSON is never written to a file. jq's error messages can quote the input, so they are discarded.
# "Sensitive value" = an attribute Terraform marks sensitive AND that holds something. The provider marks some
# attributes it never fills (google_sql_user.password on an IAM user), so null, "", [] and {} are not findings.
# A path is attribute names joined by `.`, with `[]` for a list element; a root output is `output <name>`.
# An element of a list called `env` is `[NAME]`, its variable's name, so the allowlist can name one variable. A name
# that is not plain capitals, digits and underscores, or is itself sensitive, stays `[]`.
# Run from MAIN's checkout: the PR's own scripts are never executed.
# Exit: 0 clean; 1 an unlisted sensitive value; 2 the state could not be read or parsed (never a pass).
# Surface path (CODEOWNERS): weakening this, or adding to the allowlist, needs ARCHITECT APPROVED.
set -uo pipefail

die() { echo "::error::check-state-sensitive: $1"; exit 2; }
allow="${1:-}"
[ -r "$allow" ] || die "allowlist '$allow' is not readable"
command -v jq >/dev/null 2>&1 || die "jq is required"

prog='
def nothing: . == null or . == "" or . == [] or . == {};
def clean: gsub("[\u0000-\u001f\u007f`]"; "?");
def elem($s; $v; $p):
  if ($p | test("(^|[.])env$")) and ($v | type) == "object" and ($s | type) == "object" and $s.name == null
    and ($v.name | type) == "string" and ($v.name | test("\\A[A-Z][A-Z0-9_]{0,63}\\z"))
  then "[\($v.name)]" else "[]" end;
def marks($s; $v; $p):
  if $s == true then (if ($v | nothing) then empty else $p end)
  elif ($s | type) == "object" then
    $s | keys_unsorted[] as $k | marks($s[$k]; $v[$k]; if $p == "" then $k else $p + "." + $k end)
  elif ($s | type) == "array" then range(0; $s | length) as $i | marks($s[$i]; $v[$i]; $p + elem($s[$i]; $v[$i]; $p))
  else empty end;
input
| if ((.format_version // "") | startswith("1.")) and (.values.root_module | type) == "object" then .
  else error("shape") end
| .values as $vals
| [$vals.root_module | recurse(.child_modules[]?) | .resources[]?] as $res
| "resources=\($res | length)",
  ($res[]
    | if (.address | type) == "string" and (.values | type) == "object" and (.sensitive_values | type) == "object"
      then . else error("shape") end
    | (.address | clean) as $a
    | marks(.sensitive_values; .values; "") | "\($a) \(clean)"),
  (($vals.outputs // {}) | to_entries[]
    | select(.value.sensitive != false) | select(.value.value | nothing | not)
    | "output \(.key | clean)")
'
out="$(jq -rn "$prog" 2>/dev/null)" || die "could not read or parse the state (terraform show -json)"
count="$(printf '%s\n' "$out" | head -n1)"
[[ "$count" =~ ^resources=[1-9][0-9]*$ ]] || die "the state holds no resource: not the state this check is for"

bad=0
while IFS= read -r line; do
  [ -n "$line" ] || continue
  if grep -Fxq -- "$line" <(grep -v '^[[:space:]]*\(#\|$\)' "$allow"); then
    echo "allowed: $line"
  else
    echo "::error::unexpected sensitive value in state: $line"
    bad=1
  fi
done < <(printf '%s\n' "$out" | tail -n +2 | LC_ALL=C sort -u)

if [ "$bad" = 0 ]; then
  echo "check-state-sensitive: ok (${count#resources=} resource(s))"
else
  echo "check-state-sensitive: FAILED. Stop and take the names above to the Architect (infra#162)."
fi
exit "$bad"
