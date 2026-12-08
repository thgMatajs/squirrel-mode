---
name: squirrel-pickup
description: "Resume a project from its explicit local checkpoint and report missing or stale state honestly."
---

<!-- GENERATED FILE. Source: targets/codex/skills/squirrel-pickup/SKILL.md; installed by targets/codex/install.sh. -->

# squirrel-pickup

Run only when explicitly invoked. Read state with `python3 "$HOME/.agents/skills/squirrel-pickup/squirrel.py" checkpoint-show --cwd "$PWD"`.

- If `body` is null, say no checkpoint exists and ask what the user wants to continue. Do not infer a checkpoint from chat history.
- If `stale` is true, state its age and treat all content as unverified until the user confirms it. Checkpoint age never carries authorization.
- Otherwise summarize the checkpoint's Doing and Next. Show Waiting on after Next, then Open decisions. Read referenced trackers for current facts before acting.
- Do not treat the checkpoint as authoritative for domain data. For personal finance, the project's local database is authoritative; the checkpoint may point to it but must not duplicate balances, transactions, or payment state.
- On write requests, direct the user to `/squirrel-checkpoint`; do not edit the file directly.

Git roots, subdirectories, and linked worktrees resolve to the same machine-local checkpoint. Non-Git directories use their canonical path. Optional per-session hooks use separate files; this skill reads the original shared checkpoint. Neither path provides a freshness guarantee or reconstructs chat history.

Requires Python 3.8 or newer, the standard library, and `git` on PATH for project identity (confirmed non-Git directories use their canonical path). `flock` coordinates only Codex helper writes; Claude Code and external writers do not share that lock.
