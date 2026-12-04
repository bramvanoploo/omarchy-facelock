#!/usr/bin/env bash
# Tests the require_ir config reader/editor in scripts/facelock-helper.
# Run: bash tests/require-ir-test.sh
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=../scripts/facelock-helper
source "$HERE/scripts/facelock-helper"
set +e
restart_facelock_daemon() { :; }

fail=0
check() { # desc expected actual
  if [[ "$2" == "$3" ]]; then
    echo "ok   - $1"
  else
    echo "FAIL - $1 (expected '$2', got '$3')"
    fail=$((fail + 1))
  fi
}

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cfg="$TMP/config.toml"
export FACELOCK_CONFIG_OVERRIDE="$cfg"

rm -f "$cfg"
check "missing config defaults to true" "true" "$(get_require_ir)"

printf 'require_ir = false\n' >"$cfg"
check "top-level false is read" "false" "$(get_require_ir)"

printf '[security]\nrequire_ir=false\n' >"$cfg"
check "security section without spaces is read" "false" "$(get_require_ir)"

printf '[audit]\nrequire_ir = false\n' >"$cfg"
check "require_ir outside [security] is ignored" "true" "$(get_require_ir)"

printf '[security]\n# nothing\n[[security]]\nrequire_ir = false\n' >"$cfg"
check "[[security]] header does not leak security section" "true" "$(get_require_ir)"

printf '[foo.security]\nrequire_ir = false\n' >"$cfg"
check "[foo.security] is not treated as [security]" "true" "$(get_require_ir)"

rm -f "$cfg"
do_set_require_ir false
check "fresh file gets require_ir = false" "false" "$(get_require_ir)"
if grep -qE 'abort_if_ssh' "$cfg"; then a=present; else a=missing; fi
check "fresh file does not add abort_if_ssh = false" "missing" "$a"

printf '[security]\nrequire_ir = true\nabort_if_ssh = true\n' >"$cfg"
do_set_require_ir false
check "false preserves abort_if_ssh = true" "true" "$(grep -qE '^abort_if_ssh = true$' "$cfg" && echo true || echo false)"

do_set_require_ir true
check "true resets require_ir to default" "true" "$(get_require_ir)"
if grep -qE '^abort_if_ssh = true$' "$cfg"; then a=preserved; else a=removed; fi
check "true preserves abort_if_ssh" "preserved" "$a"

h1=$(sha256sum "$cfg")
do_set_require_ir true
h2=$(sha256sum "$cfg")
check "setting true twice is a no-op" "$h1" "$h2"

do_set_require_ir false
check "false again reads false" "false" "$(get_require_ir)"

# Whitespace-varied [security] header must not get a duplicate table on false.
printf '[other]\nx = 1\n\n[ security ]\nabort_if_ssh = true\n' >"$cfg"
do_set_require_ir false
n=$(grep -cE '^[[:space:]]*\[[[:space:]]*security[[:space:]]*\]' "$cfg")
check "do_set_require_ir: spaced header not duplicated" "1" "$n"
check "do_set_require_ir: spaced header gets require_ir = false" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"
check "do_set_require_ir: spaced header keeps abort_if_ssh" "yes" "$(grep -qE '^abort_if_ssh = true$' "$cfg" && echo yes || echo no)"

exit $((fail > 0))
