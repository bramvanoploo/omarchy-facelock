#!/usr/bin/env bash
# Tests that the root-owned IR helper is installed from the *published release*
# fetched from the plugin's upstream, not from the user-writable plugin checkout:
# install_set_ir_helper() must fetch the release tag over the configured upstream
# URL into a throwaway repository (ignoring user/system git config), and the
# elevated step must read the pinned digest, extract the helper, compare it with
# the root-owned record and install it - so no user-writable file is verified and
# then re-opened, and a release that differs from the recorded one is refused.
# Run: bash tests/root-helper-install-test.sh
set -u

HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC_HELPER="$HERE/scripts/facelock-helper"
SRC_SET_IR="$HERE/scripts/facelock-set-ir"
SRC_SUMS="$HERE/scripts/root-helpers.sha256"

fail=0
# The CI runner has no git identity; the fixture commits and tags, so supply one.
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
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

# sudo stub: records the call and runs it as this (non-root) test user. The
# elevated step drops the root-only ownership flags itself when it is not root.
mkdir -p "$TMP/bin"
CALLS="$TMP/calls"
cat >"$TMP/bin/sudo" <<STUB
#!/usr/bin/env bash
printf 'sudo %s\n' "\$*" >>"$CALLS"
exec "\$@"
STUB
chmod +x "$TMP/bin/sudo"
export PATH="$TMP/bin:$PATH"

export FACELOCK_SET_IR_HELPER="$TMP/libexec/omarchy-facelock-set-ir"
DEST="$FACELOCK_SET_IR_HELPER"
# The root-owned record of the accepted release, standing in for
# /etc/omarchy-facelock/root-helpers.sha256.
mkdir -p "$TMP/etc"
export FACELOCK_ROOT_POLICY_OVERRIDE="$TMP/etc/root-helpers.sha256"
POLICY="$FACELOCK_ROOT_POLICY_OVERRIDE"
# Keep every temporary repository the install creates inside the test sandbox so
# the run can assert that none of them are left behind.
mkdir -p "$TMP/tmpdir"
export TMPDIR="$TMP/tmpdir"
published_set_ir() { git -C "$UP" show "v1.2.2:scripts/facelock-set-ir"; }
fix_sums() { # make $PUB's checksum file match whatever helper it now carries
  printf '%s  scripts/facelock-set-ir\n' \
    "$(sha256sum "$PUB/scripts/facelock-set-ir" | awk '{print $1}')" \
    >"$PUB/scripts/root-helpers.sha256"
}

# --- the published release: what the upstream serves -------------------------
PUB="$TMP/pub"; UP="$TMP/upstream.git"
initpub() { # fresh release tree, committed and tagged upstream
  rm -rf "$PUB"; mkdir -p "$PUB/scripts"
  cp "$SRC_HELPER" "$SRC_SET_IR" "$SRC_SUMS" "$PUB/scripts/"
  printf '{ "version": "1.2.2" }\n' >"$PUB/manifest.json"
  git -C "$PUB" init -q
}
publish() { # commit whatever is in $PUB and re-publish it at tag v1.2.2
  git -C "$PUB" add -A
  git -C "$PUB" -c user.email=t@example.com -c user.name=t commit -qm release
  git -C "$PUB" tag -f -m release v1.2.2
  rm -rf "$UP"; git clone -q --bare "$PUB" "$UP"
}

# --- the installed plugin checkout: attacker-writable by definition ----------
mkcheckout() { # $1 = upstream URL baked into the copied helper (the seam under test)
  CHK="$TMP/checkout"
  rm -rf "$CHK"; mkdir -p "$CHK/scripts"
  sed "s#^SET_IR_UPSTREAM_URL=.*#SET_IR_UPSTREAM_URL=\"$1\"#" "$SRC_HELPER" \
    >"$CHK/scripts/facelock-helper"
  chmod +x "$CHK/scripts/facelock-helper"
  cp "$SRC_SET_IR" "$SRC_SUMS" "$CHK/scripts/"
  printf '{ "version": "1.2.2" }\n' >"$CHK/manifest.json"
}
set_manifest_version() { # $1 = version string as the checkout claims it
  printf '{ "version": "%s" }\n' "$1" >"$CHK/manifest.json"
}
run_install() { # -> sets $rc
  bash "$CHK/scripts/facelock-helper" install-set-ir-helper >"$TMP/out" 2>&1
  rc=$?
}
nonzero() { (( rc != 0 )) && echo yes || echo no; }

initpub; publish
mkcheckout "$UP"

# Shape of the install path: the helper bytes are extracted and hashed inside the
# elevated step, and no file staged by the ordinary user is ever handed to root.
check "no user-staged helper crosses the boundary" "no"  "$(grep -qF '$repo/helper' "$SRC_HELPER" && echo yes || echo no)"
check "elevated step extracts the helper itself"   "yes" "$(grep -qF 'cat-file blob' "$SRC_HELPER" && echo yes || echo no)"

# 1. The finding's attack: the checkout's helper *and* its pinned checksum are
#    tampered, committed consistently with each other, and tagged - the values
#    agree, but they are not the published release. Install must ignore all of
#    it and take the upstream bytes.
git -C "$CHK" init -q
git -C "$CHK" add -A
git -C "$CHK" -c user.email=t@example.com -c user.name=t commit -qm fixture
printf '\necho TAMPERED\n' >>"$CHK/scripts/facelock-set-ir"
printf '%s  scripts/facelock-set-ir\n' "$(sha256sum "$CHK/scripts/facelock-set-ir" | awk '{print $1}')" \
  >"$CHK/scripts/root-helpers.sha256"
git -C "$CHK" add -A
git -C "$CHK" -c user.email=t@example.com -c user.name=t commit -qm "forged, self-consistent release"
git -C "$CHK" tag -f v1.2.2
run_install
check "forged checkout: exit 0"            "0"   "$rc"
check "forged checkout: not TAMPERED"      "no"  "$(grep -q TAMPERED "$DEST" && echo yes || echo no)"
check "forged checkout: published bytes"   "yes" "$(cmp -s "$DEST" <(published_set_ir) && echo yes || echo no)"
check "forged checkout: mode 0755"         "755" "$(stat -c %a "$DEST" 2>/dev/null)"
check "forged checkout: elevated step"     "yes" "$(grep -q '^sudo sh -s -- ' "$CALLS" && echo yes || echo no)"
good="$TMP/good"; cp "$DEST" "$good"

# 2. A poisoned ~/.gitconfig rewrites the upstream URL to an attacker repo that
#    serves a matching tag: the fetch must not be redirected.
EVIL="$TMP/evil.git"; rm -rf "$EVIL"; mkdir -p "$TMP/evilpub/scripts"
cp "$SRC_HELPER" "$TMP/evilpub/scripts/"
printf 'echo EVIL\n' >"$TMP/evilpub/scripts/facelock-set-ir"
printf '%s  scripts/facelock-set-ir\n' "$(sha256sum "$TMP/evilpub/scripts/facelock-set-ir" | awk '{print $1}')" \
  >"$TMP/evilpub/scripts/root-helpers.sha256"
git -C "$TMP/evilpub" init -q
git -C "$TMP/evilpub" add -A
git -C "$TMP/evilpub" -c user.email=t@example.com -c user.name=t commit -qm evil
git -C "$TMP/evilpub" tag v1.2.2
git clone -q --bare "$TMP/evilpub" "$EVIL"
mkdir -p "$TMP/home"
cat >"$TMP/home/.gitconfig" <<CFG
[url "$EVIL"]
	insteadOf = $UP
CFG
rm -f "$DEST"
HOME="$TMP/home" bash "$CHK/scripts/facelock-helper" install-set-ir-helper >"$TMP/out" 2>&1
rc=$?
check "poisoned gitconfig: exit 0"         "0"    "$rc"
check "poisoned gitconfig: not EVIL"       "no"   "$(grep -q EVIL "$DEST" && echo yes || echo no)"
check "poisoned gitconfig: published bytes" "yes" "$(cmp -s "$DEST" <(published_set_ir) && echo yes || echo no)"

# 3. The checkout claims a version the upstream has never published -> refused,
#    previously installed helper untouched.
set_manifest_version 9.9.9
run_install
check "unpublished version: non-zero"      "yes" "$(nonzero)"
check "unpublished version: refused msg"   "yes" "$(grep -qi 'could not fetch' "$TMP/out" && echo yes || echo no)"
check "unpublished version: dest kept"     "yes" "$(cmp -s "$DEST" "$good" && echo yes || echo no)"
set_manifest_version 1.2.2

# 4. Published release with no checksum entry -> refused.
initpub; printf '# no entries here\n' >"$PUB/scripts/root-helpers.sha256"; publish
rm -f "$DEST"
run_install
check "no checksum entry: non-zero"        "yes" "$(nonzero)"
check "no checksum entry: refused msg"     "yes" "$(grep -qi 'no reviewed-release checksum' "$TMP/out" && echo yes || echo no)"

# 5. Published release whose helper no longer matches its own pinned digest
#    (a mis-tagged or rolled release) -> refused.
initpub; printf '\necho BROKEN\n' >>"$PUB/scripts/facelock-set-ir"; publish
rm -f "$DEST"
run_install
check "digest mismatch: non-zero"          "yes" "$(nonzero)"
check "digest mismatch: refused msg"       "yes" "$(grep -qi 'does not match the reviewed release' "$TMP/out" && echo yes || echo no)"

# 6. A version string that is not a plain x.y.z is refused before any fetch.
initpub; publish
set_manifest_version '../../evil; touch pwned'
rm -f "$DEST" "$TMP/pwned"
run_install
check "bad version: non-zero"              "yes"    "$(nonzero)"
check "bad version: refused msg"           "yes"    "$(grep -qi 'no release version' "$TMP/out" && echo yes || echo no)"
check "bad version: nothing installed"     ""       "$(stat -c %a "$DEST" 2>/dev/null)"

# 7. The record: the accepted release is pinned on the root side, so a later
#    release that disagrees with it cannot silently replace the root helper.
published_digest() {
  git -C "$UP" show v1.2.2:scripts/root-helpers.sha256 |
    awk '$2 == "scripts/facelock-set-ir" { print $1; }'
}
initpub; publish
set_manifest_version 1.2.2
rm -f "$DEST"
run_install
check "matching release: exit 0"           "0"   "$rc"
check "record pins the digest"             "yes" "$(grep -qF "$(published_digest)" "$POLICY" && echo yes || echo no)"
check "record names the commit"            "yes" "$(grep -Eq '# Recorded from refs/tags/v1\.2\.2 at commit [0-9a-f]{40}' "$POLICY" && echo yes || echo no)"
good2="$TMP/good2"; cp "$DEST" "$good2"

# 8. Upstream moves the tag to a different release that is self-consistent with
#    its own checksum file: still refused, because the record binds the helper to
#    the release that was set up.
printf '\necho MOVED\n' >>"$PUB/scripts/facelock-set-ir"
fix_sums
publish
run_install
check "moved tag: non-zero"                "yes" "$(nonzero)"
check "moved tag: refused msg"             "yes" "$(grep -qi 'differs from the release recorded' "$TMP/out" && echo yes || echo no)"
check "moved tag: names the record"        "yes" "$(grep -qF "$POLICY" "$TMP/out" && echo yes || echo no)"
check "moved tag: dest kept"               "yes" "$(cmp -s "$DEST" "$good2" && echo yes || echo no)"
check "moved tag: helper not MOVED"        "no"  "$(grep -q MOVED "$DEST" && echo yes || echo no)"

# 9. Removing the record by hand is the documented way to accept a new release.
rm -f "$POLICY"
run_install
check "re-pin after rm record: exit 0"     "0"   "$rc"
check "re-pin after rm record: MOVED"      "yes" "$(grep -q MOVED "$DEST" && echo yes || echo no)"

# 10. Every path, refusals included, cleans up the throwaway upstream clone.
check "no release repos left behind"       "0"   "$(find "$TMP/tmpdir" -mindepth 1 | wc -l)"

echo
if (( fail )); then
  echo "$fail check(s) failed"
  exit 1
fi
echo "all checks passed"
