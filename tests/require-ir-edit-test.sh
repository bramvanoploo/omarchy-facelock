#!/usr/bin/env bash
# Tests the require_ir editor do_set_require_ir in scripts/facelock-helper:
# TOML parse/validate, no duplicate [security] table (whitespace-tolerant),
# policy preservation, concurrent-edit protection, and atomic rollback when the
# daemon restart is not confirmed.
# Run: bash tests/require-ir-edit-test.sh
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"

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

mkdir -p "$TMP/bin" "$TMP/etc_facelock"
cat >"$TMP/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  restart)
    if [[ -n "${STUB_CALL_LOG:-}" ]]; then echo "restart" >>"$STUB_CALL_LOG"; fi
    exit "${STUB_RESTART_RC:-0}"
    ;;
  is-active)
    if [[ -n "${STUB_CALL_LOG:-}" ]]; then echo "is-active" >>"$STUB_CALL_LOG"; fi
    exit "${STUB_ISACTIVE_RC:-0}"
    ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/systemctl"

cfg="$TMP/etc_facelock/config.toml"
export TEST_ETC_FACELOCK="$TMP/etc_facelock"

cat >"$TMP/bin/sudo" <<'STUB'
#!/usr/bin/env bash
# Optionally simulate an admin modifying config.toml during the sudo prompt.
if [[ -n "${SIMULATE_ADMIN_EDIT_DURING_SUDO:-}" ]]; then
  printf '%s' "$SIMULATE_ADMIN_EDIT_DURING_SUDO" > "$TEST_ETC_FACELOCK/config.toml"
fi
exec python3 -c '
import os, sys
etc_dir = os.environ["TEST_ETC_FACELOCK"]
args = [a.replace("/etc/facelock", etc_dir) for a in sys.argv[1:]]
os.execvp(args[0], args)
' "$@"
STUB
chmod +x "$TMP/bin/sudo"
export PATH="$TMP/bin:$PATH"

# Count bare [security] tables (ignores [[security]] and [security.foo]).
sec_count() { grep -cE '^[[:space:]]*\[[[:space:]]*security[[:space:]]*\]' "$cfg"; }

# The editor lives in scripts/facelock-helper; source it and call
# do_set_require_ir, with the sudo stub redirecting /etc/facelock to $TMP.
# shellcheck source=../scripts/facelock-helper
source "$HERE/scripts/facelock-helper"
set +e

run() { # val -> sets $rc; callers may pre-set STUB_RESTART_RC / STUB_ISACTIVE_RC
  local rrc="${STUB_RESTART_RC:-0}" arc="${STUB_ISACTIVE_RC:-0}"
  unset STUB_RESTART_RC STUB_ISACTIVE_RC
  ( export STUB_RESTART_RC="$rrc" STUB_ISACTIVE_RC="$arc"
    do_set_require_ir "$1" ) >/dev/null 2>&1
  rc=$?
}

# 1. Whitespace-varied header must not be duplicated when setting false.
printf '[other]\nx = 1\n\n[ security ]\nabort_if_ssh = true\n' >"$cfg"
run false
check "spaced header: single [security] table" "1" "$(sec_count)"
check "spaced header: require_ir=false added"  "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"
check "spaced header: abort_if_ssh preserved"  "yes" "$(grep -qE '^abort_if_ssh = true$' "$cfg" && echo yes || echo no)"
check "spaced header: exit 0"                  "0"   "$rc"

# 2. No [security] table at all -> exactly one appended.
printf '[other]\nx = 1\n' >"$cfg"
run false
check "no section: one [security] added"  "1"   "$(sec_count)"
check "no section: require_ir=false"      "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"

# 3. [security.foo] sub-table is not treated as the [security] table.
printf '[security]\nx = 1\n\n[security.foo]\ny = 2\n' >"$cfg"
run false
check "sub-table: require_ir under [security]"  "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"
check "sub-table: [security.foo] intact"        "yes" "$(grep -qE '^\[security\.foo\]$' "$cfg" && echo yes || echo no)"

# 4. true resets require_ir to the commented default, preserving other keys.
printf '[security]\nrequire_ir = false\nabort_if_ssh = true\n' >"$cfg"
run true
check "true: abort_if_ssh preserved"  "yes" "$(grep -qE '^abort_if_ssh = true$' "$cfg" && echo yes || echo no)"
check "true: no active require_ir"    "no"  "$(grep -qE '^[[:space:]]*require_ir[[:space:]]*=[[:space:]]*false' "$cfg" && echo yes || echo no)"

# 5. Invalid TOML is refused: non-zero exit, file untouched.
printf '[security]\nrequire_ir = true\n[security]\n' >"$cfg"
before=$(sha256sum "$cfg")
run false
check "invalid TOML: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "invalid TOML: file unchanged" "$before" "$(sha256sum "$cfg")"

# 6. Restart failure is reported (non-zero) and rolls back config.
printf '[security]\nrequire_ir = true\nabort_if_ssh = true\n' >"$cfg"
before=$(sha256sum "$cfg")
STUB_RESTART_RC=1 run false
check "restart fails: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "restart fails: config rolled back to exact original bytes" "$before" "$(sha256sum "$cfg")"

# 7. Daemon not active after restart is reported (non-zero) and rolls back config.
printf '[security]\nrequire_ir = true\nabort_if_ssh = true\n' >"$cfg"
before=$(sha256sum "$cfg")
STUB_ISACTIVE_RC=1 run false
check "daemon inactive: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "daemon inactive: config rolled back to exact original bytes" "$before" "$(sha256sum "$cfg")"

# 8. Fresh config creation rolled back (removed) if daemon restart fails.
rm -f "$cfg"
STUB_RESTART_RC=1 run false
check "fresh config + restart fails: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "fresh config + restart fails: newly created config removed" "absent" "$([[ ! -e "$cfg" ]] && echo absent || echo present)"

# 9. Admin edit during sudo prompt is preserved (not overwritten by stale read).
printf '[security]\nrequire_ir = true\n' >"$cfg"
( export SIMULATE_ADMIN_EDIT_DURING_SUDO=$'[security]\nrequire_ir = true\nabort_if_ssh = true\nmax_attempts = 3\n'
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "admin edit during sudo prompt: exit 0" "0" "$rc"
check "admin edit during sudo prompt: require_ir updated" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"
check "admin edit during sudo prompt: admin abort_if_ssh preserved" "yes" "$(grep -qE '^abort_if_ssh = true$' "$cfg" && echo yes || echo no)"
check "admin edit during sudo prompt: admin max_attempts preserved" "yes" "$(grep -qE '^max_attempts = 3$' "$cfg" && echo yes || echo no)"

# 10. Caller FACELOCK_CONFIG_OVERRIDE cannot redirect do_set_require_ir write.
printf '[security]\nrequire_ir = true\n' >"$cfg"
printf '[security]\nrequire_ir = true\n' >"$TMP/evil.toml"
evil_before=$(sha256sum "$TMP/evil.toml")
( export FACELOCK_CONFIG_OVERRIDE="$TMP/evil.toml"
  do_set_require_ir false ) >/dev/null 2>&1
check "override isolation: evil target untouched" "$evil_before" "$(sha256sum "$TMP/evil.toml")"
check "override isolation: real target updated" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"

exit $((fail > 0))
