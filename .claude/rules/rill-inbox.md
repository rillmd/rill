---
paths:
  - "inbox/**"
---

# Inbox Rules — Rill

`inbox/` is the **input layer (immutable)** — incoming information from external sources and personal journals.

```
inbox/
├── journal/      # Shallow Think: chronological journal
├── meetings/     # Meeting notes (source-type: meeting)
├── tweets/       # Tweets (source-type: tweet)
├── web-clips/    # Web Clips (source-type: web-clip)
├── think-outputs/ # Think output recirculation
└── sources/      # Other external inputs
```

Each subdirectory has `.processed` (tracking) and `_organized/` (organized versions).

## Core Principle: Immutability

**Original files in inbox/ are read-only.** No appending, no modifying. New input → new file (especially strict for journal/ — microfile strategy). Creating organized versions in `_organized/` is allowed.

Violations break Git-as-transaction-log, corrupt `.processed` tracking, and break `/distill` idempotency.

## `_organized/` Convention

Each subdirectory has `_organized/`. Organized filenames match originals. `source:` references prefer `_organized/` if a same-named file exists there.

## `.processed` Format

Tracks processed files (Git-tracked, shared state):

- `journal/`: one filename per line
- Others (`meetings/`, `tweets/`, `web-clips/`, `sources/`): `filename:status` (status: `organized` / `extracted` / `skipped`)

## Subdirectory-Specific Rules

Each subdirectory has its own `CLAUDE.md` (on-demand loaded): `journal/` (microfile strategy), `meetings/` (participants + organized format), `tweets/`, `web-clips/`, `sources/`.

## Frontmatter Basics

```yaml
---
created: YYYY-MM-DDTHH:MM+09:00
source-type: meeting | tweet | web-clip | journal | ...
original-source: "Google Meet Gemini Notes"  # optional
---
```

See `rill-data-model.md` for details.

## Comments on Vault Files

A journal file with `source-type: reading-comment` holds the user's comments on the file named in `source:`. It is their own thinking, like any other journal entry; the quoted lines (`>`) are not.

When `source:` is inside a `workspace/`, `tasks/` or `projects/` unit, the comments are also input to that work. `rill comments open <unit>` lists those nobody has addressed, and the session hook hands them to a session working there. After dealing with one, add a line under `## Comments` in the unit's state file (`_workspace.md`, `_task.md` or `_project.md`):

```markdown
- [comment](../../inbox/journal/2026-01-02-100000.md#1) — what was done, linking the file that shows it
```

The link with its number is what marks the comment as addressed, so write it only when the comment has been dealt with, including when the answer is to change nothing.

## File Naming

- journal: `YYYY-MM-DD-HHmmss.md` (auto via `rill log`)
- meetings / tweets / web-clips: `YYYY-MM-DD-description.md` or `YYYY-MM-DD-HHmmss-slug.md`

## PII / Contact Information

**Do not write contacts (email, phone) in inbox/.** They belong only in `knowledge/people/` or `knowledge/orgs/` (ADR-047). See `rill-knowledge.md`.
