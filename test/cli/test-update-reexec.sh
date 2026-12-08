#!/usr/bin/env bash
# test-update-reexec.sh — `rill update` re-runs itself with the pulled code
#
# Bash reads bin/rill when it starts, so a `git pull` of the source inside
# `rill update` used to leave the rest of that run on the old code. The fix
# re-execs the pulled bin/rill once (guarded by RILL_UPDATE_REEXEC). This
# test builds a throwaway upstream + source clone, lands an upstream commit
# that adds a marker to the reprojection step, and checks that the first
# `rill update` after the pull already runs the new step, exactly once, with
# the original arguments.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TMP_ROOT="$(mktemp -d -t rill-update-reexec-XXXXXX)"
trap 'rm -rf "$TMP_ROOT"' EXIT

export HOME="$TMP_ROOT/home"
mkdir -p "$HOME"
export GIT_AUTHOR_NAME="rill-test" GIT_AUTHOR_EMAIL="rill-test@example.invalid"
export GIT_COMMITTER_NAME="rill-test" GIT_COMMITTER_EMAIL="rill-test@example.invalid"
unset RILL_UPDATE_REEXEC

fail() { echo "FAIL: $*" >&2; exit 1; }
pass() { echo "  PASS: $*"; }

# Upstream: a git repo holding the current working tree (not just HEAD, so
# uncommitted changes under test are included).
UPSTREAM="$TMP_ROOT/upstream"
mkdir -p "$UPSTREAM"
(cd "$REPO_ROOT" && tar --exclude=.git -cf - .) | (cd "$UPSTREAM" && tar -xf -)
git -C "$UPSTREAM" init -q
git -C "$UPSTREAM" add -A
git -C "$UPSTREAM" commit -q -m "base"

SOURCE="$TMP_ROOT/source"
git clone -q "$UPSTREAM" "$SOURCE"
export RILL_SOURCE="$SOURCE"

VAULT_A="$TMP_ROOT/vault-a"
VAULT_B="$TMP_ROOT/vault-b"
"$SOURCE/bin/rill" init "$VAULT_A" --name vault-a --no-default >/dev/null
"$SOURCE/bin/rill" init "$VAULT_B" --name vault-b --no-default >/dev/null

# Upstream commit: the reprojection pass now prints a marker per vault.
python3 - "$UPSTREAM/bin/rill" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
anchor = '        # Rebuild managed-files.txt from source (picks up new files).\n'
assert s.count(anchor) == 1, "anchor not found in cmd_update"
s = s.replace(anchor, '        echo "REEXEC-MARKER vault=$vname pwd=$PWD"\n' + anchor)
open(p, "w").write(s)
PY
git -C "$UPSTREAM" commit -q -am "add marker step"

echo "=== first update after an upstream change runs the new code ==="
out="$TMP_ROOT/out1.txt"
# Run from inside a vault: the re-exec'd process must keep the caller's
# working directory (exec does not change it), so cwd-based vault lookup
# behaves the same in both runs.
(cd "$VAULT_A" && "$SOURCE/bin/rill" update --vault vault-a) >"$out" 2>&1 || { cat "$out"; fail "rill update exited non-zero"; }

[ "$(git -C "$SOURCE" rev-parse HEAD)" = "$(git -C "$UPSTREAM" rev-parse HEAD)" ] \
  || fail "source was not pulled"
pass "source pulled to upstream HEAD"

n="$(grep -c 'REEXEC-MARKER' "$out" || true)"
[ "$n" = "1" ] || { cat "$out"; fail "expected the new step to run once, ran $n times"; }
pass "new reprojection step ran in the same invocation, once"

grep -q 'REEXEC-MARKER vault=vault-a' "$out" || fail "marker not for vault-a"
grep -q 'vault=vault-b' "$out" && fail "--vault was lost on re-exec (vault-b processed)"
pass "--vault argument preserved across the re-exec"

vault_a_real="$(cd "$VAULT_A" && pwd -P)"
grep -Eq "REEXEC-MARKER vault=vault-a pwd=($VAULT_A|$vault_a_real)\$" "$out" \
  || { cat "$out"; fail "re-exec'd run did not keep the caller's working directory"; }
pass "caller's working directory kept across the re-exec"

n="$(grep -c 're-running update with the new code' "$out" || true)"
[ "$n" = "1" ] || fail "expected one re-exec notice, got $n"
n="$(grep -c '^Updating source at' "$out" || true)"
[ "$n" = "1" ] || fail "expected one pull, got $n"
pass "pulled once, re-exec'd once"

echo "=== no upstream change: no re-exec ==="
out="$TMP_ROOT/out2.txt"
"$SOURCE/bin/rill" update --vault vault-a >"$out" 2>&1 || { cat "$out"; fail "second update failed"; }
grep -q 're-running update' "$out" && fail "re-exec'd although HEAD did not move"
[ "$(grep -c 'REEXEC-MARKER' "$out" || true)" = "1" ] || fail "marker step missing on plain run"
pass "plain update runs once without re-exec"

echo "=== --global-only pulls but does not re-exec into reprojection ==="
python3 - "$UPSTREAM/README.md" <<'PY'
import sys
open(sys.argv[1], "a").write("\nupstream touch\n")
PY
git -C "$UPSTREAM" commit -q -am "touch readme"
out="$TMP_ROOT/out3.txt"
"$SOURCE/bin/rill" update --global-only >"$out" 2>&1 || { cat "$out"; fail "--global-only failed"; }
grep -q 're-running update' "$out" && fail "--global-only re-exec'd"
grep -q 'REEXEC-MARKER' "$out" && fail "--global-only reprojected"
pass "--global-only stays global"

echo "=== guard set: no pull, no re-exec ==="
out="$TMP_ROOT/out4.txt"
RILL_UPDATE_REEXEC=1 "$SOURCE/bin/rill" update --vault vault-b >"$out" 2>&1 || { cat "$out"; fail "guarded run failed"; }
grep -q '^Updating source at' "$out" && fail "guarded run pulled again"
grep -q 'REEXEC-MARKER vault=vault-b' "$out" || fail "guarded run did not reproject"
pass "guarded run skips the pull and reprojects"

echo ""
echo "ALL PASSED: test-update-reexec"
