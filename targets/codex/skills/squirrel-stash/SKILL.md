---
description: "Save one user-confirmed durable memory to the global or current project's existing Markdown hoard."
---

<!-- GENERATED FILE. Source: targets/codex/skills/squirrel-stash/SKILL.md; installed by targets/codex/install.sh. -->

# squirrel-stash

Only save on an explicit user request. Hoard memories are durable and reusable; do not promote an unverified inference from chat into a fact.

1. Choose `global` only for a user preference or correction that applies across projects. Choose `project` for repository conventions or decisions. Project memories use the existing Claude-compatible basename+cksum slug for the canonical repository root, so root and subdirectory access works; worktree-specific legacy hoards are not searched or merged automatically.
2. Show the proposed title, body, source, and source date to the user. Source must identify where the fact came from (for example, “user correction in this conversation”); use today's UTC date only when the source date is unknown and label it accordingly.
3. Never store credentials or personal-finance amounts, transactions, or payment states. The local domain database is authoritative; a memory may point to a rule or database location.
4. After user confirmation, send the body on stdin to the helper's `memory-write` operation with scope, title, type, tags, source, and source date. For a changed fact, use `--supersedes <old-id>` so the old entry remains as history. Do not edit old memory bodies.
5. Confirm the resulting layer and title in one line.

This Codex skill writes through its bundled helper, not Claude Code's `Write` tool or any auto-approval hook. Existing Markdown memories remain readable. Requires Python 3.8 or newer, standard library only.
