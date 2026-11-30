---
description: "Search the global hoard and only the current project's own memories, then read selected entries."
---

<!-- GENERATED FILE. Source: targets/codex/skills/squirrel-dig/SKILL.md; installed by targets/codex/install.sh. -->

# squirrel-dig

Use the bundled helper at `"$HOME/.agents/skills/squirrel-dig/squirrel.py"`.

1. Search with `search --scope both --cwd "$PWD" --query '<terms>' --limit N`. The limit is 1–10; default to 5. Results contain titles and short snippets only. Search does not traverse other project directories.
2. If project identity cannot be resolved, search `global` only and report that no project layer was queried. Never substitute another project's slug.
3. Show the bounded result list. Read only a memory the user selects, using `memory-read --scope global|project --cwd "$PWD" --id '<id>'`. Project scope uses the canonical repository-root legacy basename+cksum slug for compatibility with Claude-created memories.
4. The helper increments uses and last_used only for an explicitly selected read. Do not auto-inject memories or mark search results as used. Use `--all` only when the user asks for superseded history.

The helper accepts only regular, non-symlink, single-link files and safe memory IDs. It uses atomic updates and a per-layer lock. It does not claim Codex tool auto-approval. Requires Python 3.8 or newer, standard library only.
