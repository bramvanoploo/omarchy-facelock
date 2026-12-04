#!/usr/bin/env bash
# Tests that the root-owned IR helper is installed from the *reviewed release*,
# not from the user-writable plugin checkout: install_set_ir_helper() must read
# the helper from the git object at HEAD and verify it against the pinned
# checksum in scripts/root-helpers.sha256.
# Run: bash tests/root-helper-install-test.sh
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC_HELPER="$HERE/scripts/facelock-helper"
SRC_SET_IR="$HERE/scripts/facelock-set-ir"
SRC_SUMS="$HERE/scripts/root-helpers.sha256"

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

# sudo stub: records the call, drops the -o/-g ownership flags (a non-root test
# process cannot chown to root), then runs the rest for real.
mkdir -p "$TMP/bin"
CALLS="$TMP/calls"
cat >"$TMP/bin/sudo" <<STUB
#!/usr/bin/env bash
printf 'sudo %s\n' "\$*" >>"$CALLS"
args=(); skip=0
for a in "\$@"; do
  if (( skip )); then skip=0; continue; fi
  case "\$a" in -o|-g) skip=1; continue ;; esac
  args+=("\$a")
done
exec "\${args[@]}"
STUB
chmod +x "$TMP/bin/sudo"
export PATH="$TMP/bin:$PATH"

export FACELOCK_SET_IR_HELPER="$TMP/libexec/omarchy-facelock-set-ir"
DEST="$FACELOCK_SET_IR_HELPER"

# A plugin checkout is a git clone, so build one the same way.
REPO="$TMP/repo"
mkrepo() { # seed a fresh checkout at a commit with the real files
  rm -rf "$REPO"; mkdir -p "$REPO/scripts"
  cp "$SRC_HELPER" "$SRC_SET_IR" "$SRC_SUMS" "$REPO/scripts/"
  git -C "$REPO" init -q
  git -C "$REPO" -c user.email=t@example.com -c user.name=t add -A
  git -C "$REPO" -c user.email=t@example.com -c user.name=t commit -qm fixture
}
run_install() { # -> sets $rc
  bash "$REPO/scripts/facelock-helper" install-set-ir-helper >"$TMP/out" 2>&1
  rc=$?
}
committed_set_ir() { git -C "$REPO" show "HEAD:scripts/facelock-set-ir"; }

mkrepo

# 1. Clean checkout -> installed from the git object, root intent recorded.
run_install
check "clean checkout: exit 0"          "0"   "$rc"
check "clean checkout: installed"       "yes" "$(cmp -s "$DEST" <(committed_set_ir) && echo yes || echo no)"
check "clean checkout: mode 0755"       "755" "$(stat -c %a "$DEST" 2>/dev/null)"
check "clean checkout: sudo install"    "yes" "$(grep -q '^sudo install -D -o root -g root -m 0755' "$CALLS" && echo yes || echo no)"

# 2. The real attack: the working tree is tampered, the commit is not. The
#    installed bytes must still be the committed (reviewed) ones.
printf '\necho TAMPERED\n' >>"$REPO/scripts/facelock-set-ir"
rm -f "$DEST"
run_install
check "tampered worktree: exit 0"        "0"     "$rc"
check "tampered worktree: not installed" "no"    "$(grep -q TAMPERED "$DEST" && echo yes || echo no)"
check "tampered worktree: reviewed bytes" "yes"  "$(cmp -s "$DEST" <(committed_set_ir) && echo yes || echo no)"

# 3. Committed helper that does not match the pinned checksum -> refused, and
#    the previously installed copy is left alone.
good="$TMP/good"; cp "$DEST" "$good"
git -C "$REPO" add -A
git -C "$REPO" -c user.email=t@example.com -c user.name=t commit -qm tampered
run_install
check "checksum mismatch: non-zero"      "yes" "$( (( rc != 0 )) && echo yes || echo no)"
check "checksum mismatch: refused msg"   "yes" "$(grep -qi 'does not match the reviewed release' "$TMP/out" && echo yes || echo no)"
check "checksum mismatch: dest untouched" "yes" "$(cmp -s "$DEST" "$good" && echo yes || echo no)"

# 4. No pinned checksum entry -> refused.
git -C "$REPO" checkout -q HEAD~1 -- scripts/facelock-set-ir
printf '# no entries here\n' >"$REPO/scripts/root-helpers.sha256"
git -C "$REPO" add -A
git -C "$REPO" -c user.email=t@example.com -c user.name=t commit -qm nosums
run_install
check "no checksum entry: non-zero"      "yes" "$( (( rc != 0 )) && echo yes || echo no)"
check "no checksum entry: refused msg"   "yes" "$(grep -qi 'no reviewed-release checksum' "$TMP/out" && echo yes || echo no)"

# 5. Not a git checkout (no verified release to authenticate against) -> refused.
PLAIN="$TMP/plain"; mkdir -p "$PLAIN/scripts"
cp "$SRC_HELPER" "$SRC_SET_IR" "$SRC_SUMS" "$PLAIN/scripts/"
bash "$PLAIN/scripts/facelock-helper" install-set-ir-helper >"$TMP/out" 2>&1
rc=$?
check "non-git checkout: non-zero"       "yes" "$( (( rc != 0 )) && echo yes || echo no)"
check "non-git checkout: refused msg"    "yes" "$(grep -qi 'not committed in this plugin checkout' "$TMP/out" && echo yes || echo no)"

echo
if (( fail )); then
  echo "$fail check(s) failed"
  exit 1
fi
echo "all checks passed"
