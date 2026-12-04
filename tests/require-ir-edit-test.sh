#!/usr/bin/env bash
# Tests the require_ir editor do_set_require_ir in scripts/facelock-helper:
# TOML parse/validate, no duplicate [security] table (whitespace-tolerant),
# policy preservation, and non-zero exit when the daemon restart is not
# confirmed. It runs unprivileged against FACELOCK_CONFIG_OVERRIDE, exactly
# like the unprivileged half of the real flow; the sudo'd install/systemctl
# side is exercised via stubs in tests/helper-test.sh.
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

# Stub systemctl so the helper's restart + is-active checks are controllable.
mkdir -p "$TMP/bin"
cat >"$TMP/bin/systemctl" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  restart)   exit "${STUB_RESTART_RC:-0}" ;;
  is-active) exit "${STUB_ISACTIVE_RC:-0}" ;;
esac
exit 0
STUB
chmod +x "$TMP/bin/systemctl"
export PATH="$TMP/bin:$PATH"

cfg="$TMP/config.toml"
# Non-root, so the helper honours FACELOCK_CONFIG_OVERRIDE instead of /etc.
export FACELOCK_CONFIG_OVERRIDE="$cfg"

# Count bare [security] tables (ignores [[security]] and [security.foo]).
sec_count() { grep -cE '^[[:space:]]*\[[[:space:]]*security[[:space:]]*\]' "$cfg"; }

# The editor lives in scripts/facelock-helper; source it and call the
# function the same way the do-set-require-ir dispatch does. With
# FACELOCK_CONFIG_OVERRIDE set the run never invokes sudo, and the systemctl
# stub above intercepts the restart.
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

# 6. Restart failure is reported (non-zero), not silently swallowed.
printf '[security]\nrequire_ir = true\n' >"$cfg"
STUB_RESTART_RC=1 run false
check "restart fails: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"

# 7. Daemon not active after restart is reported (non-zero).
printf '[security]\nrequire_ir = true\n' >"$cfg"
STUB_ISACTIVE_RC=1 run false
check "daemon inactive: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"

exit $((fail > 0))
