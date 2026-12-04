#!/usr/bin/env bash
# Tests the require_ir config reader/editor in scripts/facelock-helper.
# Run: bash tests/require-ir-test.sh
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/bin" "$TMP/etc_facelock"
cfg="$TMP/etc_facelock/config.toml"
export FACELOCK_CONFIG_OVERRIDE="$cfg"
export TEST_ETC_FACELOCK="$TMP/etc_facelock"

cat >"$TMP/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$TMP/bin/systemctl"

cat >"$TMP/bin/sudo" <<'STUB'
#!/usr/bin/env bash
exec python3 -c '
import os, sys
etc_dir = os.environ["TEST_ETC_FACELOCK"]
args = [a.replace("/etc/facelock", etc_dir) for a in sys.argv[1:]]
os.execvp(args[0], args)
' "$@"
STUB
chmod +x "$TMP/bin/sudo"
export PATH="$TMP/bin:$PATH"

# shellcheck source=../scripts/facelock-helper
source "$HERE/scripts/facelock-helper"
set +e

fail=0
check() { # desc expected actual
  if [[ "$2" == "$3" ]]; then
    echo "ok   - $1"
  else
    echo "FAIL - $1 (expected '$2', got '$3')"
    fail=$((fail + 1))
  fi
}

rm -f "$cfg"
check "missing config defaults to true" "true" "$(get_require_ir)"

printf '[security]\nrequire_ir = false\n' >"$cfg"
chmod 000 "$cfg"
if [[ $EUID -ne 0 ]]; then
  check "unreadable config returns unknown" "unknown" "$(get_require_ir)"
fi
chmod 644 "$cfg"

chmod 000 "$TMP/etc_facelock"
if [[ $EUID -ne 0 ]]; then
  check "unsearchable config dir returns unknown" "unknown" "$(get_require_ir)"
fi
chmod 755 "$TMP/etc_facelock"

printf 'require_ir = false\n' >"$cfg"
check "top-level require_ir outside [security] is unknown" "unknown" "$(get_require_ir)"

printf '[security]\nrequire_ir=false\n' >"$cfg"
check "security section without spaces is read" "false" "$(get_require_ir)"

printf '[ security ]\nrequire_ir = false\n' >"$cfg"
check "spaced [ security ] header is read" "false" "$(get_require_ir)"

printf '["security"]\nrequire_ir = false\n' >"$cfg"
check "quoted [\"security\"] header is read" "false" "$(get_require_ir)"

printf 'security.require_ir = false\n' >"$cfg"
check "dotted security.require_ir is read" "false" "$(get_require_ir)"

printf 'security = { require_ir = false }\n' >"$cfg"
check "inline security table is read" "false" "$(get_require_ir)"

printf 'note = """\n[security]\nrequire_ir = false\n"""\n' >"$cfg"
check "multiline string literal does not spoof policy" "true" "$(get_require_ir)"

printf '[audit]\nrequire_ir = false\n' >"$cfg"
check "require_ir outside [security] is ignored" "true" "$(get_require_ir)"

printf '[security]\n# nothing\n[[audit]]\nrequire_ir = false\n' >"$cfg"
check "[[audit]] array table does not leak security section" "true" "$(get_require_ir)"

printf '[security]\n# nothing\n[[security]]\nrequire_ir = false\n' >"$cfg"
check "invalid TOML ([security] + [[security]]) returns unknown" "unknown" "$(get_require_ir)"

printf '[security]\nrequire_ir = "false"\n' >"$cfg"
check "non-boolean require_ir returns unknown" "unknown" "$(get_require_ir)"

printf '[security]\nrequire_ir = 0\n' >"$cfg"
check "integer require_ir returns unknown" "unknown" "$(get_require_ir)"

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
