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
    if [[ -n "${STUB_CHECK_STAGE_MODE:-}" ]]; then
      for d in "$TEST_ETC_FACELOCK"/.config.toml.stage.*; do
        [[ -d "$d" ]] && stat -c '%a' "$d" >>"$STUB_CHECK_STAGE_MODE"
      done
    fi
    if [[ -n "${STUB_ADMIN_EDIT_DURING_RESTART:-}" ]]; then
      printf '%s' "$STUB_ADMIN_EDIT_DURING_RESTART" >"$TEST_ETC_FACELOCK/config.toml"
    fi
    if [[ -n "${STUB_ADMIN_CHMOD_DURING_RESTART:-}" ]]; then
      chmod "$STUB_ADMIN_CHMOD_DURING_RESTART" "$TEST_ETC_FACELOCK/config.toml"
    fi
    if [[ -n "${STUB_ADMIN_REPLACE_SAME_BYTES:-}" ]]; then
      tmp_rep="$TEST_ETC_FACELOCK/.admin_rep.tmp"
      cp "$TEST_ETC_FACELOCK/config.toml" "$tmp_rep"
      chmod 0644 "$tmp_rep"
      mv -T "$tmp_rep" "$TEST_ETC_FACELOCK/config.toml"
    fi
    if [[ -n "${STUB_ADMIN_ACL_DURING_RESTART:-}" ]]; then
      python3 -c '
import os, struct, sys
p = sys.argv[1]
acl = struct.pack("<I", 2) + b"".join([
    struct.pack("<HHI", 0x01, 6, 0xFFFFFFFF),
    struct.pack("<HHI", 0x02, 4, 65534),
    struct.pack("<HHI", 0x04, 4, 0xFFFFFFFF),
    struct.pack("<HHI", 0x10, 4, 0xFFFFFFFF),
    struct.pack("<HHI", 0x20, 0, 0xFFFFFFFF),
])
os.setxattr(p, "system.posix_acl_access", acl)
' "$TEST_ETC_FACELOCK/config.toml"
    fi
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
import ctypes, errno, os, stat, sys
etc_dir = os.environ["TEST_ETC_FACELOCK"]
args = [a.replace("/etc/facelock", etc_dir) for a in sys.argv[1:]]
cmd = args
if len(cmd) >= 3 and cmd[0] == "env" and cmd[1] == "-C":
    os.chdir(cmd[2])
    cmd = cmd[3:]
fail_spec = os.environ.get("STUB_FAIL_DIR_FSYNC_CALLS", "")
race_spec = os.environ.get("STUB_RACE_BEFORE_RENAMEAT2_CALL", "")
if (fail_spec or race_spec) and cmd[0] == "python3":
    idx = 1
    while idx < len(cmd) and cmd[idx].startswith("-") and cmd[idx] != "-c":
        idx += 1
    if idx + 1 < len(cmd) and cmd[idx] == "-c":
        if fail_spec:
            fail_calls = {int(x) for x in fail_spec.split(",") if x}
            dir_sync_count = [0]
            orig_fsync = os.fsync
            def wrapped_fsync(fd):
                if stat.S_ISDIR(os.fstat(fd).st_mode):
                    dir_sync_count[0] += 1
                    if dir_sync_count[0] in fail_calls:
                        raise OSError(errno.EIO, "simulated directory fsync failure")
                return orig_fsync(fd)
            os.fsync = wrapped_fsync
        if race_spec:
            target_call = int(race_spec)
            race_count = [0]
            race_content = os.environ.get("STUB_RACE_CONTENT", "")
            race_chmod = os.environ.get("STUB_RACE_CHMOD", "")
            orig_cdll = ctypes.CDLL
            class WrappedLib:
                def __init__(self, inner):
                    self._inner = inner
                def __getattr__(self, name):
                    return getattr(self._inner, name)
                def renameat2(self, sfd, src, dfd, dst, flags):
                    race_count[0] += 1
                    if race_count[0] == target_call:
                        cfg_p = os.path.join(etc_dir, "config.toml")
                        if race_content:
                            with open(cfg_p, "w") as rf:
                                rf.write(race_content)
                        if race_chmod:
                            os.chmod(cfg_p, int(race_chmod, 8))
                    return self._inner.renameat2(sfd, src, dfd, dst, flags)
            ctypes.CDLL = lambda *a, **kw: WrappedLib(orig_cdll(*a, **kw))
        sys.argv = ["-c"] + cmd[idx + 2:]
        exec(compile(cmd[idx + 1], "<sudo-stub>", "exec"), {"__name__": "__main__"})
        sys.exit(0)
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

# 11. Rollback skips if administrator edited file after commit (during restart).
printf '[security]\nrequire_ir = true\n' >"$cfg"
( export STUB_RESTART_RC=1
  export STUB_ADMIN_EDIT_DURING_RESTART=$'[security]\nrequire_ir = false\nabort_if_ssh = true\n# admin newer edit\n'
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "rollback skipped on newer content edit: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "rollback skipped on newer content edit: admin edit preserved" "yes" "$(grep -q '# admin newer edit' "$cfg" && echo yes || echo no)"

# 12. Rollback skips on permission-only change after commit (chmod during restart).
printf '[security]\nrequire_ir = true\n' >"$cfg"
chmod 0644 "$cfg"
( export STUB_RESTART_RC=1
  export STUB_ADMIN_CHMOD_DURING_RESTART=0640
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "rollback skipped on permission-only edit: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "rollback skipped on permission-only edit: mode 640 preserved" "640" "$(stat -c '%a' "$cfg")"
check "rollback skipped on permission-only edit: committed bytes kept" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"

# 13. Staging directory is strictly private (0700) and cleaned up afterwards.
printf '[security]\nrequire_ir = true\n' >"$cfg"
stage_log="$TMP/stage_mode.log"
: >"$stage_log"
( export STUB_CHECK_STAGE_MODE="$stage_log"
  do_set_require_ir false ) >/dev/null 2>&1
check "private staging: stage dir mode is 700" "700" "$(head -n1 "$stage_log")"
check "private staging: no stage dir left after commit" "0" "$(find "$TMP/etc_facelock" -maxdepth 1 -name '.config.toml.stage.*' | wc -l)"

# 14. POSIX access ACL is preserved across update and across rollback.
printf '[security]\nrequire_ir = true\n' >"$cfg"
chmod 0640 "$cfg"
acl_supported=$(python3 -c '
import errno, os, struct, sys
p = sys.argv[1]
# ACL_EA_VERSION=2; USER_OBJ(rw-), USER(nobody=65534,r--), GROUP_OBJ(r--), MASK(r--), OTHER(---)
acl = struct.pack("<I", 2) + b"".join([
    struct.pack("<HHI", 0x01, 6, 0xFFFFFFFF),
    struct.pack("<HHI", 0x02, 4, 65534),
    struct.pack("<HHI", 0x04, 4, 0xFFFFFFFF),
    struct.pack("<HHI", 0x10, 4, 0xFFFFFFFF),
    struct.pack("<HHI", 0x20, 0, 0xFFFFFFFF),
])
try:
    os.setxattr(p, "system.posix_acl_access", acl)
    print("yes")
except OSError as e:
    if e.errno in (errno.ENOTSUP, errno.EOPNOTSUPP):
        print("no")
    else:
        raise
' "$cfg")
if [[ "$acl_supported" == "yes" ]]; then
  acl_before=$(python3 -c 'import os, sys; print(os.getxattr(sys.argv[1], "system.posix_acl_access").hex())' "$cfg")
  run false
  acl_after=$(python3 -c 'import os, sys; print(os.getxattr(sys.argv[1], "system.posix_acl_access").hex())' "$cfg")
  check "ACL preserved on commit: mode 640" "640" "$(stat -c '%a' "$cfg")"
  check "ACL preserved on commit: xattr identical" "$acl_before" "$acl_after"

  STUB_RESTART_RC=1 run true
  acl_rollback=$(python3 -c 'import os, sys; print(os.getxattr(sys.argv[1], "system.posix_acl_access").hex())' "$cfg")
  check "ACL preserved on rollback: mode 640" "640" "$(stat -c '%a' "$cfg")"
  check "ACL preserved on rollback: xattr identical" "$acl_before" "$acl_rollback"
  check "ACL preserved on rollback: content restored" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"

  # 15. ACL-only change after commit skips rollback and preserves newer ACL.
  printf '[security]\nrequire_ir = true\n' >"$cfg"
  chmod 0644 "$cfg"
  ( export STUB_RESTART_RC=1 STUB_ADMIN_ACL_DURING_RESTART=1
    do_set_require_ir false ) >/dev/null 2>&1
  rc=$?
  acl_after_edit=$(python3 -c 'import errno, os, sys
try:
    print(len(os.getxattr(sys.argv[1], "system.posix_acl_access")))
except OSError as e:
    print("none" if e.errno == errno.ENODATA else "err")' "$cfg")
  check "rollback skipped on ACL-only edit: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
  check "rollback skipped on ACL-only edit: newer ACL kept" "44" "$acl_after_edit"
  check "rollback skipped on ACL-only edit: committed bytes kept" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"
fi

# 16. Fresh config + permission-only edit during restart preserves file (not unlinked).
rm -f "$cfg"
( export STUB_RESTART_RC=1 STUB_ADMIN_CHMOD_DURING_RESTART=0640
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "fresh config + chmod during restart: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "fresh config + chmod during restart: file kept" "present" "$([[ -f "$cfg" ]] && echo present || echo absent)"
check "fresh config + chmod during restart: mode 640 preserved" "640" "$(stat -c '%a' "$cfg")"

# 17. Replaced inode with identical bytes+mode during restart skips rollback.
printf '[security]\nrequire_ir = true\n' >"$cfg"
chmod 0644 "$cfg"
( export STUB_RESTART_RC=1 STUB_ADMIN_REPLACE_SAME_BYTES=1
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "rollback skipped on same-bytes inode replacement: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "rollback skipped on same-bytes inode replacement: newer inode kept" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"

# 18. Directory sync failure after commit recovers config without restarting daemon on unsynced commit.
printf '[security]\nrequire_ir = true\nabort_if_ssh = true\n' >"$cfg"
before=$(sha256sum "$cfg")
call_log="$TMP/sync_fail_calls.log"
: >"$call_log"
( export STUB_FAIL_DIR_FSYNC_CALLS=1 STUB_CALL_LOG="$call_log"
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "dir sync fails after commit: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "dir sync fails after commit: config recovered to original bytes" "$before" "$(sha256sum "$cfg")"
check "dir sync fails after commit: systemctl not invoked on unsynced commit" "0" "$(wc -l < "$call_log")"

# 19. Directory sync failure during recovery too -> backup.toml is preserved on disk.
printf '[security]\nrequire_ir = true\nabort_if_ssh = true\n' >"$cfg"
err_out=$( ( export STUB_FAIL_DIR_FSYNC_CALLS=1,2
  do_set_require_ir false ) 2>&1 >/dev/null )
rc=$?
backup_count=$(find "$TMP/etc_facelock" -path '*/.config.toml.stage.*/backup.toml' | wc -l)
check "dir sync fails in commit + recovery: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "dir sync fails in commit + recovery: backup preserved on disk" "1" "$backup_count"
check "dir sync fails in commit + recovery: backup path reported" "yes" "$(grep -q 'Error: rollback failed.*backup retained at' <<<"$err_out" && echo yes || echo no)"
rm -rf "$TMP/etc_facelock"/.config.toml.stage.*

# 20. Dotted security.require_ir and security.abort_if_ssh round-trip cleanly.
printf 'security.require_ir = false\nsecurity.abort_if_ssh = true\n' >"$cfg"
run true
check "dotted policy -> true: exit 0" "0" "$rc"
check "dotted policy -> true: get_require_ir reads true" "true" "$(FACELOCK_CONFIG_OVERRIDE="$cfg" get_require_ir)"
check "dotted policy -> true: abort_if_ssh preserved" "True" "$(python3 -c 'import tomllib, sys; print(tomllib.loads(open(sys.argv[1]).read())["security"]["abort_if_ssh"])' "$cfg")"
run false
check "dotted policy -> false: exit 0" "0" "$rc"
check "dotted policy -> false: get_require_ir reads false" "false" "$(FACELOCK_CONFIG_OVERRIDE="$cfg" get_require_ir)"

# 21. Dotted security.abort_if_ssh without require_ir -> set false succeeds.
printf 'security.abort_if_ssh = true\n' >"$cfg"
run false
check "dotted security without require_ir -> false: exit 0" "0" "$rc"
check "dotted security without require_ir -> false: get_require_ir reads false" "false" "$(FACELOCK_CONFIG_OVERRIDE="$cfg" get_require_ir)"
check "dotted security without require_ir -> false: abort_if_ssh preserved" "True" "$(python3 -c 'import tomllib, sys; print(tomllib.loads(open(sys.argv[1]).read())["security"]["abort_if_ssh"])' "$cfg")"

# 22. Inline security table round-trip cleanly.
printf 'security = { require_ir = false, abort_if_ssh = true }\n' >"$cfg"
run true
check "inline security -> true: exit 0" "0" "$rc"
check "inline security -> true: get_require_ir reads true" "true" "$(FACELOCK_CONFIG_OVERRIDE="$cfg" get_require_ir)"
check "inline security -> true: abort_if_ssh preserved" "True" "$(python3 -c 'import tomllib, sys; print(tomllib.loads(open(sys.argv[1]).read())["security"]["abort_if_ssh"])' "$cfg")"

# 23. Quoted ["security"] header and multiline-string decoy work accurately.
printf '["security"]\nrequire_ir = false\nabort_if_ssh = true\n' >"$cfg"
run true
check "quoted header -> true: exit 0" "0" "$rc"
check "quoted header -> true: get_require_ir reads true" "true" "$(FACELOCK_CONFIG_OVERRIDE="$cfg" get_require_ir)"

printf 'note = """\n[security]\nrequire_ir = false\n"""\n' >"$cfg"
run false
check "multiline decoy -> false: exit 0" "0" "$rc"
check "multiline decoy -> false: get_require_ir reads false" "false" "$(FACELOCK_CONFIG_OVERRIDE="$cfg" get_require_ir)"
check "multiline decoy -> false: note string intact" "yes" "$(python3 -c 'import tomllib, sys; d = tomllib.loads(open(sys.argv[1]).read()); print("yes" if "[security]\nrequire_ir = false" in d["note"] else "no")' "$cfg")"

# 24. Non-table security value is refused cleanly.
printf 'security = "bad"\n' >"$cfg"
before=$(sha256sum "$cfg")
run false
check "non-table security: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "non-table security: file unchanged" "$before" "$(sha256sum "$cfg")"

# 25. Isolated Python interpreter (-I) and trusted cwd (/) ignore poisoned imports in launch cwd/PYTHONPATH.
mkdir -p "$TMP/poison_cwd"
printf 'raise RuntimeError("POISONED IMPORT!")\n' >"$TMP/poison_cwd/tomllib.py"
printf '[security]\nrequire_ir = true\n' >"$cfg"
(
  cd "$TMP/poison_cwd" || exit 1
  export PYTHONPATH="$TMP/poison_cwd"
  FACELOCK_CONFIG_OVERRIDE="$cfg" get_require_ir >/dev/null && do_set_require_ir false >/dev/null
) 2>"$TMP/poison_err.log"
rc=$?
check "isolated python: poisoned cwd/PYTHONPATH tomllib.py ignored (exit 0)" "0" "$rc"
check "isolated python: no poisoned import error" "no" "$(grep -q 'POISONED IMPORT' "$TMP/poison_err.log" && echo yes || echo no)"
check "isolated python: real update succeeded" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"

# 26. Concurrent admin edit right before RENAME_EXCHANGE on commit is preserved (not lost).
printf '[security]\nrequire_ir = true\n' >"$cfg"
( export STUB_RACE_BEFORE_RENAMEAT2_CALL=1
  export STUB_RACE_CONTENT=$'[security]\nrequire_ir = true\n# micro-race admin edit\n'
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "renameat2 commit race: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "renameat2 commit race: admin edit preserved" "yes" "$(grep -q '# micro-race admin edit' "$cfg" && echo yes || echo no)"

# 27. Concurrent admin chmod right before RENAME_EXCHANGE on rollback is preserved.
printf '[security]\nrequire_ir = true\n' >"$cfg"
chmod 0644 "$cfg"
( export STUB_RESTART_RC=1
  export STUB_RACE_BEFORE_RENAMEAT2_CALL=2
  export STUB_RACE_CHMOD=0640
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "renameat2 rollback race (chmod): non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "renameat2 rollback race (chmod): mode 640 preserved" "640" "$(stat -c '%a' "$cfg")"
check "renameat2 rollback race (chmod): committed bytes kept" "yes" "$(grep -qE '^require_ir = false$' "$cfg" && echo yes || echo no)"

# 28. Concurrent admin edit right before RENAME_NOREPLACE removal on fresh-file rollback is preserved.
rm -f "$cfg"
( export STUB_RESTART_RC=1
  export STUB_RACE_BEFORE_RENAMEAT2_CALL=1
  export STUB_RACE_CONTENT=$'[security]\nrequire_ir = false\n# fresh race edit\n'
  do_set_require_ir false ) >/dev/null 2>&1
rc=$?
check "renameat2 fresh-file rollback race: non-zero exit" "nonzero" "$([[ $rc -ne 0 ]] && echo nonzero || echo zero)"
check "renameat2 fresh-file rollback race: file kept" "present" "$([[ -f "$cfg" ]] && echo present || echo absent)"
check "renameat2 fresh-file rollback race: admin edit preserved" "yes" "$(grep -q '# fresh race edit' "$cfg" && echo yes || echo no)"

exit $((fail > 0))
