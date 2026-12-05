#!/usr/bin/env bash
# Unit/integration tests for scripts/facelock-helper.
#
# Everything the helper touches outside itself (sudo, systemctl, pacman,
# facelock, yay/paru, pkexec, sudoedit, terminal launch, /etc and /var paths)
# is stubbed through PATH plus the FACELOCK_* path seams. Production behavior
# is unchanged: every seam defaults to the real path when unset.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$HERE/../scripts/facelock-helper"

PASS=0
FAIL=0
check() { # check <desc> <condition-cmd...>
  local desc="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    printf 'ok   - %s\n' "$desc"
    PASS=$((PASS + 1))
  else
    printf 'FAIL - %s\n' "$desc"
    FAIL=$((FAIL + 1))
  fi
}

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

BIN=$T/bin
mkdir -p "$BIN" "$T/pam" "$T/data/enrolled" "$T/sysplugins" "$T/state" \
         "$T/etc_facelock" "$T/omarchy_etc" "$T/libexec"
export HOME=$T/home
mkdir -p "$HOME/.config/omarchy"

# Minimal PATH: stubs + only the coreutils the helper needs, so real system
# binaries (yay, paru, sudo, systemctl, pacman, facelock, hyprctl...) can
# never leak in even when a stub is removed mid-test.
mkdir -p "$T/minbin"
for c in bash env awk sed grep cat rm mv ln touch chmod mkdir rmdir mktemp \
         tee sha256sum stat sleep timeout setsid cut basename dirname realpath jq head wc python3 install; do
  src=$(command -v "$c") || { printf 'missing coreutil: %s\n' "$c" >&2; exit 1; }
  ln -s "$src" "$T/minbin/$c"
done

export CALLS=$T/calls TERMS=$T/terms
: > "$CALLS"
: > "$TERMS"
export TEST_DAEMON_ACTIVE_FILE=$T/daemon_active
export TEST_PKG_REMOVED_FILE=$T/removed_pkgs
export TEST_PAM_DIR=$T/pam
export TEST_DATA_DIR=$T/data
export TEST_ETC_FACELOCK=$T/etc_facelock
export TEST_OMARCHY_ETC=$T/omarchy_etc
export TEST_LIBEXEC=$T/libexec
export FACELOCK_PAM_DIR=$T/pam
export FACELOCK_SYSTEM_PLUGIN_DIR=$T/sysplugins
export FACELOCK_STATE_DIR=$T/state
export FACELOCK_CONFIG_OVERRIDE=$T/etc_facelock/config.toml
export FACELOCK_BIN=$T/no-facelock-here
unset HYPRLAND_INSTANCE_SIGNATURE SUDO_USER
export PATH="$BIN:$T/minbin"

stub() { # stub <name> <<'EOF' ... body ... EOF
  cat > "$BIN/$1"
  chmod +x "$BIN/$1"
}

stub sudo <<'EOF'
#!/usr/bin/env bash
echo "sudo $*" >> "$CALLS"
exec python3 -c '
import os, sys
repl = [
    ("/etc/pam.d", os.environ["TEST_PAM_DIR"]),
    ("/var/lib/facelock", os.environ["TEST_DATA_DIR"]),
    ("/etc/facelock", os.environ["TEST_ETC_FACELOCK"]),
    ("/etc/omarchy-facelock", os.environ["TEST_OMARCHY_ETC"]),
    ("/usr/local/libexec", os.environ["TEST_LIBEXEC"]),
]
args = []
for a in sys.argv[1:]:
    for old, new in repl:
        a = a.replace(old, new)
    args.append(a)
os.execvp(args[0], args)
' "$@"
EOF

stub systemctl <<'EOF'
#!/usr/bin/env bash
echo "systemctl $*" >> "$CALLS"
case "$*" in
  "enable --now "*)
    [[ -n "${STUB_ENABLE_FAIL:-}" ]] && exit 1
    if [[ -z "${STUB_ENABLE_STAYS_INACTIVE:-}" && -n "${TEST_DAEMON_ACTIVE_FILE:-}" ]]; then
      echo 0 > "$TEST_DAEMON_ACTIVE_FILE"
    fi
    exit 0 ;;
  is-active*)
    if [[ -n "${TEST_DAEMON_ACTIVE_FILE:-}" && -f "$TEST_DAEMON_ACTIVE_FILE" ]]; then
      exit "$(cat "$TEST_DAEMON_ACTIVE_FILE")"
    fi
    exit "${ACTIVE_RC:-3}" ;;
  is-enabled*) exit "${ENABLED_RC:-3}" ;;
  *) exit 0 ;;
esac
EOF

stub pacman <<'EOF'
#!/usr/bin/env bash
echo "pacman $*" >> "$CALLS"
removed_file="${TEST_PKG_REMOVED_FILE:-}"
if [[ "$1" == "-Rns" ]]; then
  [[ -n "${PACMAN_REMOVE_FAIL:-}" ]] && exit 1
  if [[ -z "${PACMAN_REMOVE_STAYS_INSTALLED:-}" && -n "$removed_file" ]]; then
    for a in "$@"; do
      [[ "$a" == -* ]] && continue
      echo "$a" >> "$removed_file"
    done
  fi
  exit 0
fi
found=0
for a in "$@"; do
  [[ "$a" == -* ]] && continue
  if [[ -n "$removed_file" && -f "$removed_file" ]] && grep -qx "$a" "$removed_file" 2>/dev/null; then
    continue
  fi
  [[ " ${PKG_LIST:-} " == *" $a "* ]] && { echo "$a 1.0.0-1"; found=1; }
done
exit $((1 - found))
EOF

stub facelock <<'EOF'
#!/usr/bin/env bash
echo "facelock $*" >> "$CALLS"
case "$1" in
  --version) echo "facelock 1.8.1" ;;
  is-enrolled) [[ -n "${ENROLLED_OUT-}" ]] && printf '%s\n' "$ENROLLED_OUT" ;;
  hyprlock)
    case "${2:-}" in
      status)
        if [[ "${HYPRLOCK_STATE:-enabled}" == enabled ]]; then
          echo "Facelock hyprlock integration: enabled"
        else
          echo "Facelock hyprlock integration: disabled"
        fi ;;
    esac ;;
  pam) [[ -n "${PAM_REMOVE_FAIL:-}" ]] && exit 1 ;;
esac
exit 0
EOF

stub yay <<'EOF'
#!/usr/bin/env bash
echo "yay $*" >> "$CALLS"
exit "${AUR_RC:-0}"
EOF

stub paru <<'EOF'
#!/usr/bin/env bash
echo "paru $*" >> "$CALLS"
exit "${AUR_RC:-0}"
EOF

stub pkexec <<'EOF'
#!/usr/bin/env bash
echo "pkexec $*" >> "$CALLS"
exec "$@"
EOF

stub omarchy <<'EOF'
#!/usr/bin/env bash
echo "omarchy $*" >> "$CALLS"
EOF

stub omarchy-shell <<'EOF'
#!/usr/bin/env bash
echo '[{"id":"io.github.sirjul1337.lock-explorer","enabled":true}]'
EOF

stub omarchy-restart-gum <<'EOF'
#!/usr/bin/env bash
true
EOF

stub gum <<'EOF'
#!/usr/bin/env bash
echo "gum $*" >> "$CALLS"
exit "${GUM_EXIT:-0}"
EOF

stub uwsm-app <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "--" ]] && shift
exec "$@"
EOF

stub xdg-terminal-exec <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${@: -1}" >> "$TERMS"
EOF

stub sudoedit <<'EOF'
#!/usr/bin/env bash
echo "sudoedit $*" >> "$CALLS"
target="${@: -1}"
target="${target//\/etc\/facelock/$TEST_ETC_FACELOCK}"
if [[ -n "${EDITOR_TOUCHS_FILE:-}" ]]; then
  printf '# tuned\n' >> "$target"
fi
EOF

stub fakeeditor <<'EOF'
#!/usr/bin/env bash
echo "fakeeditor $*" >> "$CALLS"
EOF

# Default stubbed world: installed, enrolled, daemon active, IR cached.
export PKG_LIST=facelock-bin
export ACTIVE_RC=0
export ENROLLED_OUT='{"enrolled": true, "models": 2, "updated": "2024-01-01T00:00:00Z"}'
mkdir -p "$FACELOCK_STATE_DIR"
echo 1 > "$FACELOCK_STATE_DIR/ir_camera_cache"
echo 0 > "$FACELOCK_STATE_DIR/ir_camera_cache"   # deterministic hasIrCamera
echo 1 > "$FACELOCK_STATE_DIR/ir_camera_cache"
cat > "$FACELOCK_CONFIG_OVERRIDE" <<'EOF'
[security]
# require_ir = true
# abort_if_ssh = true
EOF

run() { bash "$HELPER" "$@"; }

# ---------- check_installed / status: not installed ----------
mv "$BIN/facelock" "$T/facelock.off"
out=$(run status)
check "status: not installed -> installed false, package empty" \
  jq -e '.installed == false and .version == "" and .package == ""' <<<"$out"
mv "$T/facelock.off" "$BIN/facelock"

# ---------- status: full installed contract ----------
touch "$FACELOCK_PAM_DIR/omarchy-lock-face"
mkdir -p "$FACELOCK_SYSTEM_PLUGIN_DIR/io.github.sirjul1337.lock-explorer"
touch "$FACELOCK_STATE_DIR/dismiss_lock_explorer_pam"
out=$(run status)
check "status: valid JSON" jq -e . <<<"$out"
check "status: installed + package + version" \
  jq -e '.installed == true and .package == "facelock-bin" and .version == "1.8.1"' <<<"$out"
check "status: enrollment fields" \
  jq -e '.configured == true and .enrolled == true and .modelCount == 2 and .lastUpdated == "2024-01-01T00:00:00Z"' <<<"$out"
check "status: daemon + hyprlock + requireIr" \
  jq -e '.daemonRunning == true and .hyprlockIntegrated == true and .requireIr == true' <<<"$out"
check "status: ir camera + lock explorer + pam + dismissed" \
  jq -e '.hasIrCamera == true and .lockExplorerInstalled == true and .lockExplorerEnabled == true and .lockFacePamExists == true and .lockExplorerDismissed == true' <<<"$out"

# ---------- status: hyprlock binary presence ----------
check "status: hyprlockInstalled false when hyprlock not on PATH" \
  jq -e '.hyprlockInstalled == false' <<<"$out"
touch "$BIN/hyprlock" && chmod +x "$BIN/hyprlock"
out=$(run status)
check "status: hyprlockInstalled true when hyprlock on PATH" \
  jq -e '.hyprlockInstalled == true' <<<"$out"
rm "$BIN/hyprlock"

# ---------- status variants ----------
out=$(ACTIVE_RC=3 run status)
check "status: daemon inactive" jq -e '.daemonRunning == false' <<<"$out"

out=$(HYPRLOCK_STATE=disabled run status)
check "status: hyprlock disabled via facelock" jq -e '.hyprlockIntegrated == false' <<<"$out"
echo 'auth sufficient pam_facelock.so' > "$FACELOCK_PAM_DIR/hyprlock"
out=$(HYPRLOCK_STATE=disabled run status)
check "status: hyprlock fallback greps PAM file" jq -e '.hyprlockIntegrated == true' <<<"$out"
rm "$FACELOCK_PAM_DIR/hyprlock"

echo 0 > "$FACELOCK_STATE_DIR/ir_camera_cache"
out=$(run status)
check "status: cached no-IR is respected" jq -e '.hasIrCamera == false' <<<"$out"
echo 1 > "$FACELOCK_STATE_DIR/ir_camera_cache"

jq -n '{"disabledPlugins":["io.github.sirjul1337.lock-explorer"]}' > "$HOME/.config/omarchy/shell.json"
out=$(run status)
check "status: lock explorer disabled via shell.json" \
  jq -e '.lockExplorerInstalled == true and .lockExplorerEnabled == false' <<<"$out"
rm "$HOME/.config/omarchy/shell.json"

PKG_LIST=facelock out=$(run status)
check "status: package name facelock" jq -e '.package == "facelock"' <<<"$out"
PKG_LIST=facelock-git out=$(run status)
check "status: package name facelock-git" jq -e '.package == "facelock-git"' <<<"$out"

rm -f "$FACELOCK_CONFIG_OVERRIDE"
ENROLLED_OUT='' out=$(run status)
check "status: installed but not configured" \
  jq -e '.installed == true and .configured == false and .enrolled == false' <<<"$out"
cat > "$FACELOCK_CONFIG_OVERRIDE" <<'EOF'
[security]
# require_ir = true
# abort_if_ssh = true
EOF

# ---------- unreadable config treated as unknown ----------
if [[ $EUID -ne 0 ]]; then
  printf '[security]\nrequire_ir = false\n' > "$FACELOCK_CONFIG_OVERRIDE"
  chmod 000 "$FACELOCK_CONFIG_OVERRIDE"
  out=$(run status)
  check "status: unreadable config -> requireIr null" \
    jq -e '.requireIr == null' <<<"$out"
  : > "$TERMS"
  run set-require-ir true; sleep 0.4
  check "set-require-ir true: unreadable config does not skip privileged write" \
    grep -q "do-set-require-ir true" "$TERMS"
  run require-ir-toggle 2>/dev/null
  check "require-ir-toggle: unreadable config refuses to guess false" test $? -ne 0
  chmod 644 "$FACELOCK_CONFIG_OVERRIDE"
fi

# ---------- TOML edge cases aligned between status and set-require-ir ----------
printf '[ security ]\nrequire_ir = false\n' > "$FACELOCK_CONFIG_OVERRIDE"
out=$(run status)
check "status: spaced [ security ] require_ir = false -> requireIr false" \
  jq -e '.requireIr == false' <<<"$out"
: > "$TERMS"
run set-require-ir true; sleep 0.4
check "set-require-ir true: spaced [ security ] does not skip write" \
  grep -q "do-set-require-ir true" "$TERMS"

printf 'security.require_ir = false\n' > "$FACELOCK_CONFIG_OVERRIDE"
out=$(run status)
check "status: dotted security.require_ir = false -> requireIr false" \
  jq -e '.requireIr == false' <<<"$out"
: > "$TERMS"
run set-require-ir true; sleep 0.4
check "set-require-ir true: dotted security.require_ir does not skip write" \
  grep -q "do-set-require-ir true" "$TERMS"

printf '[security]\nrequire_ir = "false"\n' > "$FACELOCK_CONFIG_OVERRIDE"
out=$(run status)
check "status: non-boolean require_ir -> requireIr null" \
  jq -e '.requireIr == null' <<<"$out"
: > "$TERMS"
run set-require-ir true; sleep 0.4
check "set-require-ir true: non-boolean require_ir does not skip write" \
  grep -q "do-set-require-ir true" "$TERMS"

cat > "$FACELOCK_CONFIG_OVERRIDE" <<'EOF'
[security]
# require_ir = true
# abort_if_ssh = true
EOF

# ---------- has_ir_camera caching ----------
rm -f "$FACELOCK_STATE_DIR/ir_camera_cache"
out=$(run status)
live=$(jq -r .hasIrCamera <<<"$out")
check "has_ir_camera_cached: live probe result is written to the cache file" \
  test "$(cat "$FACELOCK_STATE_DIR/ir_camera_cache" 2>/dev/null)" = "$([[ $live == true ]] && echo 1 || echo 0)"

# ---------- launch_terminal wrappers ----------
run hyprlock-toggle; sleep 0.4
check "hyprlock-toggle: enabled -> queues disable" grep -q 'facelock hyprlock disable' "$TERMS"
: > "$TERMS"
HYPRLOCK_STATE=disabled run hyprlock-toggle; sleep 0.4
check "hyprlock-toggle: disabled -> queues enable" grep -q 'facelock hyprlock enable' "$TERMS"

: > "$TERMS"
run enroll "Two Faces"; sleep 0.4
check "enroll: label is shell-quoted into the terminal command" grep -q 'facelock enroll -l Two\\ Faces' "$TERMS"
: > "$TERMS"
run enroll; sleep 0.4
check "enroll: no label -> plain enroll" grep -q 'sudo facelock enroll;' "$TERMS"
: > "$TERMS"
run clear; sleep 0.4
check "clear: queues sudo facelock clear -y" grep -q 'sudo facelock clear -y' "$TERMS"
: > "$TERMS"
run run tpm; sleep 0.4
check "run tpm: queues sudo facelock tpm status" grep -q 'sudo facelock tpm status' "$TERMS"

run remove >/dev/null 2>&1
check "remove: missing id rejected" test $? -ne 0
run remove 'bad id!' >/dev/null 2>&1
check "remove: invalid id rejected" test $? -ne 0
: > "$TERMS"
run remove model-7; sleep 0.4
check "remove: valid id queued" grep -q 'sudo facelock remove model-7 -y' "$TERMS"

run run bogus 2>/dev/null
check "run: unknown subcommand exits nonzero" test $? -ne 0

run frobnicate 2>/dev/null
check "unknown top-level command exits nonzero" test $? -ne 0

# ---------- dismiss lock explorer ----------
rm -f "$FACELOCK_STATE_DIR/dismiss_lock_explorer_pam"
run dismiss-lock-explorer-pam
check "dismiss-lock-explorer-pam creates state file" test -f "$FACELOCK_STATE_DIR/dismiss_lock_explorer_pam"

# ---------- require_ir toggle round trip (visible terminal path) ----------
cat > "$FACELOCK_CONFIG_OVERRIDE" <<'EOF'
[security]
# require_ir = true
abort_if_ssh = true
EOF
: > "$CALLS"
: > "$TERMS"
run require-ir-toggle
sleep 0.4  # launch_terminal backgrounds the terminal stub
check "require-ir-toggle: opens terminal running do-set-require-ir false" grep -q "do-set-require-ir false" "$TERMS"
check "require-ir-toggle: never pkexecs" bash -c "! grep -q '^pkexec ' '$CALLS'"
# Simulate what the terminal runs; this is the only way the edit happens.
run do-set-require-ir false
check "require-ir-toggle: default -> require_ir = false" grep -qE '^require_ir = false$' "$FACELOCK_CONFIG_OVERRIDE"
check "require-ir-toggle: preserves abort_if_ssh = true" grep -qE '^abort_if_ssh = true$' "$FACELOCK_CONFIG_OVERRIDE"
check "require-ir-toggle: daemon restart issued" grep -q 'systemctl restart facelock-daemon.service' "$CALLS"

run require-ir-toggle
sleep 0.4
check "require-ir-toggle: back to default names true in terminal" grep -q "do-set-require-ir true" "$TERMS"
run do-set-require-ir true
check "require-ir-toggle: back to default comments require_ir" grep -qE '^# require_ir = true$' "$FACELOCK_CONFIG_OVERRIDE"
check "require-ir-toggle: back to default preserves abort_if_ssh = true" grep -qE '^abort_if_ssh = true$' "$FACELOCK_CONFIG_OVERRIDE"

run set-require-ir maybe 2>/dev/null
check "set-require-ir: invalid value rejected" test $? -ne 0

rm -f "$TEST_ETC_FACELOCK/config.toml"
run do-set-require-ir false
check "do-set-require-ir: creates config without abort_if_ssh" \
  bash -c "grep -q 'require_ir = false' '$TEST_ETC_FACELOCK/config.toml' && ! grep -q 'abort_if_ssh' '$TEST_ETC_FACELOCK/config.toml'"

# Shape guards for the security review: the plugin must never ship or install
# code that runs as root, and no environment seam may pick a privileged path.
# The self-installing root helper (facelock-set-ir, root-helpers.sha256,
# install_set_ir_helper, FACELOCK_SET_IR_HELPER, pkexec) was removed entirely.
check "no root-executed helper script ships in the plugin" test ! -e "$HERE/../scripts/facelock-set-ir"
check "no root-helpers digest ships in the plugin" test ! -e "$HERE/../scripts/root-helpers.sha256"
check "helper never invokes pkexec" bash -c "! grep -q 'pkexec' '$HELPER'"
check "helper has no privileged-path env seam" bash -c "! grep -qE 'FACELOCK_SET_IR_HELPER|FACELOCK_ROOT_POLICY_OVERRIDE|FACELOCK_DATA_DIR|install_set_ir_helper' '$HELPER'"
check "helper never installs root code" bash -c "! grep -q 'install -D' '$HELPER'"
check "privileged functions never reference test override variables" python3 -c '
import re, sys
src = open(sys.argv[1]).read()
priv_funcs = ("do_install_lock_face_pam", "do_remove_lock_face_pam", "do_uninstall", "do_edit_config", "restart_facelock_daemon", "do_set_require_ir")
bad_vars = ("FACELOCK_PAM_DIR", "FACELOCK_DATA_DIR", "FACELOCK_CONFIG_OVERRIDE", "PAM_DIR", "CONFIG_FILE")
for fn in priv_funcs:
    m = re.search(rf"^{fn}\(\)\s*\{{(.*?)^\}}", src, re.M | re.S)
    assert m, f"missing {fn}"
    body = m.group(1)
    for v in bad_vars:
        assert v not in body, f"{fn} references {v}"
' "$HELPER"
check "BarWidget only announces Require IR enabled after status confirms it" python3 -c '
import sys
qml = open(sys.argv[1]).read()
notice_idx = qml.index("Require IR camera is now enabled.")
apply_idx = qml.index("function applyStatus(")
refresh_idx = qml.index("function refresh(")
assert apply_idx < notice_idx < refresh_idx, "enable notice must live inside applyStatus"
assert "evaluateEnableConfirmation" in qml, "BarWidget must gate enable notice on completion state"
' "$HERE/../BarWidget.qml"

# ---------- enable confirmation state tied to completion ----------
printf '[security]\nrequire_ir = false\n' > "$FACELOCK_CONFIG_OVERRIDE"
rm -f "$FACELOCK_STATE_DIR/require_ir_enable_state"
: > "$TERMS"
run set-require-ir true; sleep 0.4
out=$(run status)
check "enable state: set-require-ir true marks state pending before terminal completes" \
  jq -e '.requireIrEnableState == "pending" and .requireIrEnableToken == ""' <<<"$out"

ACTIVE_RC=1 run do-set-require-ir true >/dev/null 2>&1
out=$(run status)
check "enable state: failed daemon restart marks state failed (not ok)" \
  jq -e '.requireIrEnableState == "failed" and .requireIrEnableToken == ""' <<<"$out"

ACTIVE_RC=0 run do-set-require-ir true >/dev/null 2>&1
out=$(run status)
check "enable state: successful privileged write + daemon restart sets ok token" \
  jq -e '.requireIr == true and .requireIrEnableState == "ok" and (.requireIrEnableToken | length) > 0' <<<"$out"

ACTIVE_RC=1 run do-set-require-ir true >/dev/null 2>&1
check "enable state: unchanged config with stopped daemon exits nonzero" test $? -ne 0
out=$(run status)
check "enable state: unchanged config with stopped daemon marks failed (not ok)" \
  jq -e '.requireIrEnableState == "failed" and .requireIrEnableToken == ""' <<<"$out"

run do-set-require-ir false >/dev/null 2>&1
out=$(run status)
check "enable state: disabling IR clears prior ok token" \
  jq -e '.requireIr == false and .requireIrEnableState == "idle" and .requireIrEnableToken == ""' <<<"$out"

# ---------- install lock face PAM ----------
rm -f "$FACELOCK_PAM_DIR/omarchy-lock-face"
ln -s /etc/passwd "$FACELOCK_PAM_DIR/omarchy-lock-face"
run do-install-lock-face-pam 2>/dev/null
check "install-lock-face-pam: symlink target refused" test $? -ne 0
check "install-lock-face-pam: symlink untouched" test -L "$FACELOCK_PAM_DIR/omarchy-lock-face"
rm "$FACELOCK_PAM_DIR/omarchy-lock-face"

rm -f "$TEST_DAEMON_ACTIVE_FILE"
ACTIVE_RC=3 STUB_ENABLE_FAIL=1 run do-install-lock-face-pam 2>/dev/null
check "install-lock-face-pam: enable failure exits nonzero" test $? -ne 0
check "install-lock-face-pam: enable failure does not publish PAM file" test ! -e "$FACELOCK_PAM_DIR/omarchy-lock-face"

ACTIVE_RC=3 STUB_ENABLE_STAYS_INACTIVE=1 run do-install-lock-face-pam 2>/dev/null
check "install-lock-face-pam: inactive after enable exits nonzero" test $? -ne 0
check "install-lock-face-pam: inactive after enable does not publish PAM file" test ! -e "$FACELOCK_PAM_DIR/omarchy-lock-face"

ACTIVE_RC=3 run do-install-lock-face-pam
check "install-lock-face-pam: writes PAM file" \
  bash -c "grep -q pam_facelock.so '$FACELOCK_PAM_DIR/omarchy-lock-face' && grep -q pam_deny.so '$FACELOCK_PAM_DIR/omarchy-lock-face'"
check "install-lock-face-pam: enables daemon when inactive" \
  grep -q 'systemctl enable --now facelock-daemon.service' "$CALLS"
rm -f "$TEST_DAEMON_ACTIVE_FILE"

run do-remove-lock-face-pam
check "remove-lock-face-pam: deletes file" test ! -e "$FACELOCK_PAM_DIR/omarchy-lock-face"
run do-remove-lock-face-pam
check "remove-lock-face-pam: missing file is not an error" test $? -eq 0

# ---------- do_install ----------
# Sourced so has_ir_camera can be stubbed deterministically (no real probes).
run_ir_install() { # <ir-answer 0/1> -> runs do_install in a sourced shell
  bash -c "
    HELPER='$HELPER'
    source \"\$HELPER\"
    has_ir_camera() { [[ '$1' == 1 ]]; }
    do_install
  "
}
: > "$CALLS"
out=$(AUR_RC=0 run_ir_install 1)
check "do_install: happy path succeeds" test $? -eq 0
check "do_install: AUR install has no --noconfirm" bash -c "grep -q 'yay -S facelock-bin' '$CALLS' && ! grep -q -- '--noconfirm' '$CALLS'"
check "do_install: runs facelock setup" grep -q 'facelock setup' "$CALLS"
check "do_install: restarts the shell afterwards" grep -q 'omarchy restart shell' "$CALLS"

out=$(AUR_RC=1 run_ir_install 1 2>&1)
check "do_install: AUR failure -> nonzero exit" test $? -ne 0

mv "$BIN/yay" "$T/yay.off"
out=$(run_ir_install 1 2>&1)
check "do_install: falls back to paru" grep -q 'paru -S facelock-bin' "$CALLS"
mv "$T/yay.off" "$BIN/yay"

mv "$BIN/yay" "$T/yay.off" && mv "$BIN/paru" "$T/paru.off"
run_ir_install 1 2>/dev/null
check "do_install: no AUR helper -> nonzero exit" test $? -ne 0
mv "$T/yay.off" "$BIN/yay" && mv "$T/paru.off" "$BIN/paru"

# no IR + user cancels the warning -> setup aborts
out=$(GUM_EXIT=1 run_ir_install 0 2>&1)
check "do_install: no IR camera + cancel -> setup fails" test $? -ne 0
check "do_install: no IR + cancel keeps require_ir enabled" \
  bash -c "grep -q '# require_ir = true' '$FACELOCK_CONFIG_OVERRIDE' && ! grep -qE '^require_ir = false' '$FACELOCK_CONFIG_OVERRIDE'"

# no IR + user accepts -> require_ir=false applied, setup proceeds
: > "$CALLS"
out=$(GUM_EXIT=0 run_ir_install 0 2>&1)
check "do_install: no IR + accept succeeds" test $? -eq 0
check "do_install: no IR + accept writes require_ir = false" \
  grep -qE '^require_ir = false' "$FACELOCK_CONFIG_OVERRIDE"

# ---------- do_edit_config ----------
EDITOR=fakeeditor EDITOR_TOUCHS_FILE=1 run do-edit-config
check "edit-config: modified file restarts the daemon" \
  grep -q 'systemctl restart facelock-daemon.service' "$CALLS"
check "edit-config: edits saved back (chmod after)" grep -q '# tuned' "$FACELOCK_CONFIG_OVERRIDE"

out=$(EDITOR=fakeeditor run do-edit-config)
check "edit-config: unmodified file reports no changes" grep -q 'No changes were made' <<<"$out"

mv "$TEST_ETC_FACELOCK/config.toml" "$T/saved_config.toml"
ln -sf /etc/passwd "$TEST_ETC_FACELOCK/config.toml"
run do-edit-config 2>/dev/null
check "edit-config: symlinked config refused" test $? -ne 0
rm -f "$TEST_ETC_FACELOCK/config.toml"
mv "$T/saved_config.toml" "$TEST_ETC_FACELOCK/config.toml"

# ---------- do_uninstall ----------
PKG_LIST=facelock-bin
# Failure gate: pam removal fails -> package must NOT be removed.
printf 'auth sufficient pam_facelock.so\n' > "$TEST_PAM_DIR/login"
printf 'auth sufficient pam_facelock.so\n' > "$TEST_PAM_DIR/hibernate"
touch "$TEST_PAM_DIR/omarchy-lock-face"
: > "$CALLS"
: > "$TEST_PKG_REMOVED_FILE"
PAM_REMOVE_FAIL=1 run do-uninstall 2>&1 | grep -q "Refusing to uninstall"
check "do-uninstall: PAM removal failure blocks package removal" test $? -eq 0
check "do-uninstall: no pacman -Rns after PAM failure" bash -c "! grep -q 'pacman -Rns' '$CALLS'"
check "do-uninstall: daemon kept running after PAM failure" bash -c "! grep -q 'systemctl disable --now' '$CALLS'"

# Failure gate: pacman -Rns failure or package still installed -> aborts, keeps enrollments, never reports success.
mkdir -p "$TEST_DATA_DIR/enrolled"
touch "$TEST_DATA_DIR/facelock.db"
: > "$CALLS"
: > "$TEST_PKG_REMOVED_FILE"
out=$(PACMAN_REMOVE_FAIL=1 GUM_EXIT=0 run do-uninstall 2>&1)
check "do-uninstall: pacman failure exits nonzero" test $? -ne 0
check "do-uninstall: pacman failure never claims success" bash -c "! grep -q 'uninstalled successfully' <<<\"\$1\"" _ "$out"
check "do-uninstall: pacman failure preserves enrollment data" bash -c "test -d '$TEST_DATA_DIR/enrolled' && test -f '$TEST_DATA_DIR/facelock.db'"

: > "$TEST_PKG_REMOVED_FILE"
out=$(PACMAN_REMOVE_STAYS_INSTALLED=1 GUM_EXIT=0 run do-uninstall 2>&1)
check "do-uninstall: package still installed after pacman -Rns exits nonzero" test $? -ne 0
check "do-uninstall: incomplete removal never claims success" bash -c "! grep -q 'uninstalled successfully' <<<\"\$1\"" _ "$out"

# Separate prompt declined (GUM_EXIT=1) -> package uninstalled, enrollment data preserved.
: > "$CALLS"
: > "$TEST_PKG_REMOVED_FILE"
touch "$TEST_PAM_DIR/omarchy-lock-face"
printf 'auth sufficient pam_facelock.so\n' > "$TEST_PAM_DIR/login"
out=$(GUM_EXIT=1 run do-uninstall)
check "do-uninstall (keep data): succeeds" test $? -eq 0
check "do-uninstall (keep data): asks separately via gum confirm" grep -q 'gum confirm .*system-wide biometric enrollments' "$CALLS"
check "do-uninstall (keep data): uninstalls package" grep -q 'pacman -Rns --noconfirm facelock-bin' "$CALLS"
check "do-uninstall (keep data): preserves enrollment data" bash -c "test -d '$TEST_DATA_DIR/enrolled' && test -f '$TEST_DATA_DIR/facelock.db'"

# Enrollment deletion failure -> exits nonzero and never reports success.
: > "$TEST_PKG_REMOVED_FILE"
chmod 555 "$TEST_DATA_DIR"
out=$(GUM_EXIT=0 run do-uninstall 2>&1)
rc=$?
chmod 755 "$TEST_DATA_DIR"
check "do-uninstall: enrollment deletion failure exits nonzero" test "$rc" -ne 0
check "do-uninstall: enrollment deletion failure never claims data removed" bash -c "! grep -q 'Enrolled faces data removed' <<<\"\$1\"" _ "$out"
check "do-uninstall: enrollment deletion failure never claims uninstall success" bash -c "! grep -q 'uninstalled successfully' <<<\"\$1\"" _ "$out"

# Success path with separate enrollment deletion confirmed (GUM_EXIT=0).
: > "$CALLS"
: > "$TEST_PKG_REMOVED_FILE"
printf 'auth sufficient pam_facelock.so\n' > "$TEST_PAM_DIR/login"
printf 'auth sufficient pam_facelock.so\n' > "$TEST_PAM_DIR/hibernate"
touch "$TEST_PAM_DIR/omarchy-lock-face"
touch "$FACELOCK_STATE_DIR/ir_camera_cache" "$FACELOCK_STATE_DIR/dismiss_lock_explorer_pam" "$FACELOCK_STATE_DIR/require_ir_enable_state"
out=$(GUM_EXIT=0 run do-uninstall)
check "do-uninstall: succeeds when PAM cleans up and deletion confirmed" test $? -eq 0
check "do-uninstall: removes omarchy-lock-face PAM file" test ! -e "$TEST_PAM_DIR/omarchy-lock-face"
check "do-uninstall: pam remove per referencing service" \
  bash -c "grep -q 'facelock pam remove --service login' '$CALLS' && grep -q 'facelock pam remove --service hibernate' '$CALLS'"
check "do-uninstall: disables hyprlock + daemon" \
  bash -c "grep -q 'facelock hyprlock disable' '$CALLS' && grep -q 'systemctl disable --now facelock-daemon.service' '$CALLS'"
check "do-uninstall: pacman -Rns the found package" grep -q 'pacman -Rns --noconfirm facelock-bin' "$CALLS"
check "do-uninstall: wipes data dir and user state when confirmed" \
  bash -c "test ! -d '$TEST_DATA_DIR/enrolled' && test ! -f '$TEST_DATA_DIR/facelock.db' && test ! -f '$FACELOCK_STATE_DIR/ir_camera_cache' && test ! -f '$FACELOCK_STATE_DIR/dismiss_lock_explorer_pam' && test ! -f '$FACELOCK_STATE_DIR/require_ir_enable_state'"

# ---------- runtime override isolation for privileged operations ----------
mkdir -p "$T/evil_pam" "$T/evil_data/enrolled" "$T/evil_etc"
touch "$T/evil_pam/omarchy-lock-face" "$T/evil_data/facelock.db"
printf '[security]\nrequire_ir = true\n' > "$T/evil_etc/config.toml"
evil_cfg_before=$(sha256sum "$T/evil_etc/config.toml")
: > "$CALLS"
FACELOCK_PAM_DIR="$T/evil_pam" FACELOCK_DATA_DIR="$T/evil_data" FACELOCK_CONFIG_OVERRIDE="$T/evil_etc/config.toml" \
  run do-remove-lock-face-pam >/dev/null 2>&1
FACELOCK_PAM_DIR="$T/evil_pam" FACELOCK_DATA_DIR="$T/evil_data" FACELOCK_CONFIG_OVERRIDE="$T/evil_etc/config.toml" \
  run do-set-require-ir false >/dev/null 2>&1
: > "$TEST_PKG_REMOVED_FILE"
FACELOCK_PAM_DIR="$T/evil_pam" FACELOCK_DATA_DIR="$T/evil_data" FACELOCK_CONFIG_OVERRIDE="$T/evil_etc/config.toml" \
  run do-uninstall --purge-data >/dev/null 2>&1
check "override isolation: evil PAM file untouched" test -f "$T/evil_pam/omarchy-lock-face"
check "override isolation: evil data dir untouched" bash -c "test -d '$T/evil_data/enrolled' && test -f '$T/evil_data/facelock.db'"
check "override isolation: evil config untouched" test "$(sha256sum "$T/evil_etc/config.toml")" = "$evil_cfg_before"
check "override isolation: no evil path ever passed to sudo" bash -c "! grep -q 'evil_' '$CALLS'"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
exit $((FAIL > 0))
