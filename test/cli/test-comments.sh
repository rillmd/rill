#!/bin/bash
# test/cli/test-comments.sh - comments on vault files reach the work unit
#
# The desktop app writes comments to inbox/journal/. Covered:
#   - `rill comments open` lists the comments on one unit's files, and no other's
#   - a link to `<file>#N` from the unit marks that comment only; a link to the
#     file without a number marks nothing
#   - the session hook tells a conversation about a comment once, at its start
#     or with the next prompt after it was sent, and again after a compaction
#   - comment files from other apps, and vaults without any, change nothing
#
# Usage: bash test/cli/test-comments.sh
# Requires: bash, jq. No claude CLI, no network.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RILL="$SCRIPT_DIR/../../bin/rill"
# shellcheck source=test/assertions/lib.sh
source "$SCRIPT_DIR/../assertions/lib.sh"

WORK="$(mktemp -d)"
cleanup() {
  rm -rf "$WORK"
  rm -f "${TMPDIR:-/tmp}"/rill-sess-ccm_* 2>/dev/null || true
}
trap cleanup EXIT

export RILL_HOME="$WORK/vault"
unset RILL_WORKSPACE RILL_TAB
W=workspace/2026-01-01-demo
mkdir -p "$RILL_HOME/$W" "$RILL_HOME/$W-two" "$RILL_HOME/inbox/journal" "$RILL_HOME/.rill"
echo test > "$RILL_HOME/.rill/version"
echo "# Demo" > "$RILL_HOME/$W/_workspace.md"

hook() { # event, session, [env...]
  local ev="$1" sid="$2"; shift 2
  printf '{"session_id":"%s","prompt":"x"}' "$sid" | env "$@" "$RILL" session-hook "$ev"
}
context() { jq -r '.hookSpecificOutput.additionalContext'; }
has() { if [[ "$1" == *"$2"* ]]; then echo yes; else echo no; fi; }

assert_eq "$("$RILL" comments open "$W")" "" "no comments: prints nothing"
assert_eq "$(hook UserPromptSubmit ccm_a RILL_WORKSPACE=$W)" "" "no comments: the prompt hook is silent"

J=inbox/journal/2026-01-02-100000.md
cat > "$RILL_HOME/$J" <<MD
---
created: 2026-01-02T10:00+09:00
source-type: reading-comment
title: "Comments on Plan"
source: $W/001-plan.md
---

# Comments on Plan

<!-- comment 1 match 2 -->

> the quoted words

First remark

---
second paragraph

<!-- comment 2 file -->

Whole remark
MD
cat > "$RILL_HOME/inbox/journal/2026-01-02-110000.md" <<MD
---
source-type: reading-comment
source: "$W-two/a: b.md"
---

<!-- comment 1 file -->

Other unit
MD
printf -- '---\nsource-type: reading-comment\nsource: inbox/tweets/x.md\n---\n\n> q\n\nfrom another app\n' \
  > "$RILL_HOME/inbox/journal/2026-01-02-120000.md"
printf 'plain journal mentioning source: %s/x.md\n' "$W" > "$RILL_HOME/inbox/journal/2026-01-02-130000.md"

OUT="$("$RILL" comments open "$W/001-plan.md")"
assert_eq "$(grep -c '^\[inbox' <<< "$OUT")" "2" "both comments of the unit, and only its own"
assert_eq "$(has "$OUT" "[$J#1] on $W/001-plan.md")" yes "each names its id and file"
assert_eq "$(has "$OUT" "> the quoted words")" yes "the quote is included"
assert_eq "$(has "$OUT" "second paragraph")" yes "text after a rule line is included"
assert_eq "$(has "$OUT" "[$J#2] on $W/001-plan.md (the whole file)")" yes "a whole-file comment says so"
assert_eq "$(has "$("$RILL" comments open "$W-two")" "a: b.md")" yes "a quoted source path is read"

CTX="$(hook UserPromptSubmit ccm_a RILL_WORKSPACE=$W | context)"
assert_eq "$(has "$CTX" "First remark")" yes "an open conversation gets them with its next prompt"
assert_eq "$(hook UserPromptSubmit ccm_a RILL_WORKSPACE=$W)" "" "and only once"
CTX="$(hook SessionStart ccm_a RILL_WORKSPACE=$W | context)"
assert_eq "$(has "$CTX" "state file")$(has "$CTX" "Whole remark")" yesyes "SessionStart keeps its text and tells again"
assert_eq "$(hook UserPromptSubmit ccm_a RILL_WORKSPACE=$W)" "" "the first prompt does not repeat it"

printf '\n[file](../../%s)\n- [comment](../../%s#1) - done\n' "$J" "$J" >> "$RILL_HOME/$W/_workspace.md"
OUT="$("$RILL" comments open "$W")"
assert_eq "$(has "$OUT" "First remark")$(has "$OUT" "Whole remark")" noyes "a numbered link marks that comment only"

printf '{"session_id":"ccm_b","tool_name":"Write","tool_input":{"file_path":"%s"}}' "$RILL_HOME/$W/002.md" \
  | "$RILL" checkpoint track
CTX="$(hook UserPromptSubmit ccm_b | context)"
assert_eq "$(has "$CTX" "Whole remark")" yes "a session outside the app is matched by the files it wrote"
assert_eq "$(hook UserPromptSubmit ccm_c)" "" "a session with no work unit is told nothing"

CWD="$WORK/cwd"; mkdir -p "$CWD"
(cd "$CWD" && printf '{"prompt":"x"}' | RILL_WORKSPACE=$W "$RILL" session-hook UserPromptSubmit >/dev/null)
assert_eq "$(ls -A "$CWD")" "" "without a session id nothing is written where the session runs"

# A long comment is cut with a pointer to the command.
{ printf -- '---\nsource-type: reading-comment\nsource: %s/001-plan.md\n---\n\n<!-- comment 1 file -->\n\n' "$W"
  head -c 9000 /dev/zero | tr '\0' 'x'; echo; } > "$RILL_HOME/inbox/journal/2026-01-03-100000.md"
CTX="$(hook UserPromptSubmit ccm_a RILL_WORKSPACE=$W | context)"
assert_eq "$(has "$CTX" "rill comments open $W")" yes "a long one points at the command"
assert_eq "$([ "${#CTX}" -lt 8000 ] && echo yes)" yes "and stays short"

if "$RILL" comments open ../etc >/dev/null 2>&1; then R=ok; else R=refused; fi
assert_eq "$R" refused "a path outside the units is refused"

report_results
