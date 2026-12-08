#!/usr/bin/env bash
set -euo pipefail

# PII leak detection for non-encrypted files (ADR-047)
# Checks staged files for phone numbers and email addresses
# outside of git-crypt encrypted directories.
#
# Phone detection: broad global patterns + LLM verification to reduce false positives.
# Email detection: regex with known-safe exclusions.
#
# Vault-local allowlist: .rill/pii-allowlist.txt (one value per line, # comments).
# Values listed there are treated as not-protected (e.g. the vault owner's own
# addresses, which are tool configuration rather than third-party contact PII —
# same reasoning as the identifier sets kept vault-side per ADR-081 D81-7).
# The allowlist lives in the vault, never in this public script. Entries match
# the exact detected value (whole-string) — never a line, never a substring.

STAGED_FILES=$(git diff --cached --name-only --diff-filter=ACM | grep '\.md$' || true)
[ -z "$STAGED_FILES" ] && exit 0

# Load the vault-local allowlist (hook runs with CWD = repo root)
ALLOWLIST=$(grep -Ev '^[[:space:]]*(#|$)' .rill/pii-allowlist.txt 2>/dev/null || true)

# Drop extracted values that exactly match an allowlist entry. Whole-value
# fixed-string comparison (-Fx): allowing ann@example.com must not also
# suppress joann@example.com, and an allowlisted value must never hide a
# different value that happens to share a line with it.
filter_allowlist_values() {
  if [ -n "$ALLOWLIST" ]; then
    grep -Fxv -f <(printf '%s\n' "$ALLOWLIST") || true
  else
    cat
  fi
}

# Keep only numbered lines ("N:content") that still contain at least one
# phone value NOT allowlisted. Line context is preserved for the LLM step,
# but allowlisted values are masked out of it first — otherwise the LLM
# sees the allowlisted (real) number and answers FOUND because of it,
# blocking a line whose only non-allowlisted candidate is a false positive.
# The allowlist decision is made per extracted value, never per line.
filter_phone_lines() {
  if [ -z "$ALLOWLIST" ]; then
    cat
    return
  fi
  local pline vals remaining masked allowed out=""
  while IFS= read -r pline; do
    [ -z "$pline" ] && continue
    vals=$(printf '%s\n' "${pline#*:}" | grep -Eo \
      -e '\+[0-9]{1,3}([- .][0-9]{1,4}){1,3}[- .][0-9]{3,4}' \
      -e '0[0-9]{1,4}-[0-9]{1,4}-[0-9]{3,4}' \
      -e '\([0-9]{2,4}\) ?[0-9]{3,4}[- .][0-9]{3,4}' || true)
    remaining=$(printf '%s\n' "$vals" | filter_allowlist_values)
    if [ -n "$remaining" ]; then
      masked="$pline"
      while IFS= read -r allowed; do
        [ -z "$allowed" ] && continue
        masked="${masked//"$allowed"/[allowlisted]}"
      done <<< "$ALLOWLIST"
      out+="$masked"$'\n'
    fi
  done
  printf '%s' "$out"
}

# Filter out encrypted directories and non-PKM files
CHECK_FILES=$(echo "$STAGED_FILES" | grep -v \
  -e '^knowledge/people/' \
  -e '^knowledge/orgs/' \
  -e '^plugins/sales-crm/data/' \
  -e '^app/' \
  -e '^docs/' \
  || true)
[ -z "$CHECK_FILES" ] && exit 0

FOUND=0
PHONE_CANDIDATES=""

while IFS= read -r file; do
  [ -z "$file" ] && continue
  CONTENT=$(git show ":$file" 2>/dev/null || true)
  [ -z "$CONTENT" ] && continue

  # --- Phone number detection (global) ---
  # Broad patterns:
  #   +XX-XX-XXXX-XXXX (international; consumes 2-4 separator+digit groups
  #   so the whole number is one match — extraction must equal detection for
  #   the allowlist's exact-value comparison to hold. The final group keeps
  #   the 3-4 digit floor so version strings like +1.2.3 don't match)
  #   0X0-XXXX-XXXX (Japanese mobile)
  #   0X-XXXX-XXXX / 0XX-XXX-XXXX (Japanese landline)
  #   (XXX) XXX-XXXX (US/CA)
  PHONE_LINES=$(echo "$CONTENT" | grep -En \
    -e '\+[0-9]{1,3}([- .][0-9]{1,4}){1,3}[- .][0-9]{3,4}' \
    -e '0[0-9]{1,4}-[0-9]{1,4}-[0-9]{3,4}' \
    -e '\([0-9]{2,4}\) ?[0-9]{3,4}[- .][0-9]{3,4}' \
    | filter_phone_lines || true)

  if [ -n "$PHONE_LINES" ]; then
    while IFS= read -r line; do
      PHONE_CANDIDATES="${PHONE_CANDIDATES}${file}:${line}"$'\n'
    done <<< "$PHONE_LINES"
  fi

  # --- Email detection ---
  EMAILS=$(echo "$CONTENT" | grep -Eo '[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}' || true)
  if [ -n "$EMAILS" ]; then
    CLEAN=$(echo "$EMAILS" | grep -Ev 'noreply@|example\.|@anthropic\.com|^git@' \
      | filter_allowlist_values || true)
    if [ -n "$CLEAN" ]; then
      echo "⚠️  Email address pattern in: $file"
      echo "    $CLEAN"
      FOUND=1
    fi
  fi
done <<< "$CHECK_FILES"

# --- LLM verification for phone candidates ---
if [ -n "$PHONE_CANDIDATES" ]; then
  PHONE_CANDIDATES="${PHONE_CANDIDATES%$'\n'}"  # trim trailing newline

  PII_PROMPT="You are a PII detection assistant. Analyze the following lines from Markdown files and determine if any contain real phone numbers (personal or business contact numbers that identify a specific person or organization).

NOT phone numbers: dates (2026-03-16), timestamps (094504), file IDs (001-initial-review), version numbers, port numbers, ZIP codes, generic example numbers.

Lines to check:
$PHONE_CANDIDATES

Reply ONLY with either:
- \"FOUND\" followed by the specific lines that contain real phone numbers
- \"NONE\" if no real phone numbers are found

Be strict: only flag actual contact phone numbers."

  # Prefer claude; fall back to codex when claude is absent; else show
  # unverified candidates. Both LLM paths share the same prompt and the
  # same output contract (plain text reply starting with FOUND or NONE).
  # This hook often runs under a GUI panel's session (its Stop hook's
  # `rill autosync`), so the panel binding is dropped: the check's own
  # session must not be recorded as the panel's in the session ledger. Its
  # hooks skip autosync, which would wait on the lock held by this commit.
  # The check is a throwaway classifier that runs on every commit, so it
  # must not leave a session transcript behind (claude: --no-session-
  # persistence, codex: --ephemeral); a saved transcript would keep the
  # candidate lines it was asked about, in plain text, outside the vault.
  if command -v claude &>/dev/null; then
    LLM_RESULT=$(env -u RILL_TAB -u RILL_WORKSPACE -u RILL_ORIGIN -u RILL_CLAUDE_VERSION \
      RILL_AUTOSYNC=0 claude -p --model haiku --no-session-persistence "$PII_PROMPT" 2>/dev/null || echo "ERROR")

    if echo "$LLM_RESULT" | grep -q "^FOUND"; then
      echo "⚠️  Phone number detected (LLM verified):"
      echo "$LLM_RESULT" | tail -n +2 | sed 's/^/    /'
      FOUND=1
    fi
    # NONE or ERROR → no block
  elif command -v codex &>/dev/null; then
    CODEX_LAST_MSG=$(mktemp)
    if codex exec --skip-git-repo-check --sandbox read-only --color never --ephemeral \
        --output-last-message "$CODEX_LAST_MSG" \
        "$PII_PROMPT" </dev/null >/dev/null 2>&1; then
      LLM_RESULT=$(cat "$CODEX_LAST_MSG" 2>/dev/null || true)
    else
      LLM_RESULT="ERROR"
    fi
    rm -f "$CODEX_LAST_MSG"
    if [ -z "$LLM_RESULT" ]; then
      LLM_RESULT="ERROR"
    fi

    if echo "$LLM_RESULT" | grep -q "^FOUND"; then
      echo "⚠️  Phone number detected (LLM verified via Codex):"
      echo "$LLM_RESULT" | tail -n +2 | sed 's/^/    /'
      FOUND=1
    elif echo "$LLM_RESULT" | grep -q "^NONE"; then
      : # LLM ran and judged clean → no block
    else
      # codex exec failed, produced no output, or returned something that
      # isn't a recognized FOUND/NONE reply. Do not treat that as "no
      # PII" — fall back to the same unverified-candidates warning used
      # when no LLM is available at all.
      echo "⚠️  Possible phone number patterns (Codex verification failed or gave an unexpected response):"
      echo "$PHONE_CANDIDATES" | sed 's/^/    /'
      FOUND=1
    fi
  else
    # No claude or codex CLI: fall back to showing candidates as warnings
    echo "⚠️  Possible phone number patterns (LLM unavailable for verification):"
    echo "$PHONE_CANDIDATES" | sed 's/^/    /'
    FOUND=1
  fi
fi

if [ "$FOUND" -eq 1 ]; then
  echo ""
  echo "PII found in non-encrypted files. Move to knowledge/people/ (encrypted)."
  echo "Bypass: git commit --no-verify"
  exit 1
fi
