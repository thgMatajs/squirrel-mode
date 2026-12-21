# SPEC & Spike Note: Antigravity Sandbox Allowlist & Skill Alignment (#19)

- **Status:** Implemented
- **Issue:** `#19` (coordinated with `#18`)
- **Affected Areas:**
  - `targets/codex/runtime/squirrel.py` (`sandbox-allow`, `sandbox-revoke`, Antigravity `SessionStart` refinements)
  - `targets/antigravity/install.sh` (`--allow-sandbox` opt-in flag and `--uninstall` cleanup)
  - `targets/codex/skills/squirrel-checkpoint/SKILL.md` (explicit separation of automatic `session-write` vs. explicit `checkpoint-write`)
  - `tests/test_antigravity_compat.sh`, `docs/OTHER-TOOLS.md`

---

## 1. Capability Spike (`AGY19-01`) — Verified Result

- **Environment:** macOS (Apple Silicon), `agy` CLI `1.6.1`, `--sandbox` enabled (`sandbox-exec` / Seatbelt).
- **Method:** Ran an isolated non-interactive session via `agy --sandbox --settings /tmp/agy19-spike-a.json --effort low --disable-slash-commands -p ...` (without modifying `~/.gemini/antigravity-cli/settings.json`) with only two least-privilege entries in `permissions.allow`:
  ```json
  {
    "enableTerminalSandbox": true,
    "permissions": {
      "allow": [
        "read_file(<HOME>/.agents/skills/squirrel-checkpoint/squirrel.py)",
        "write_file(<HOME>/.squirrel/checkpoints)"
      ]
    }
  }
  ```
- **Observed Result:**
  - `python3 <HOME>/.agents/skills/squirrel-checkpoint/squirrel.py session-show --cwd <repo> --session agy19-spike-probe`: **exit `0`** inside sandbox (`revision: "missing"`).
  - `python3 <HOME>/.agents/skills/squirrel-checkpoint/squirrel.py session-write --cwd <repo> --session agy19-spike-probe --expected missing`: **exit `0`** inside sandbox (`changed: true`, atomic temp/link + lock under `~/.squirrel/checkpoints/codex-sessions-v1/<slug>/`).
- **Conclusion:** Exact 2-entry allowlist is sufficient on `agy 1.6.1`. Neither `read_file(<HOME>/.squirrel)` nor broad `~/.agents/**` wildcards are needed, keeping `~/.squirrel/profile.md`, `~/.squirrel/hoard/`, and `~/.gemini/**` out of the grant.

---

## 2. Handoff Contract for `#18` (`RHA-04` / `RHA-05`)

Verified from Antigravity's built-in `agy-customizations/docs/hooks.md`:

- **`Stop` hook:** receives `conversationId`, `cwd`, `transcriptPath`, `continuationActive`, `terminationReason`, `fullyIdle`. Stdout accepts only `{"decision": "continue", "reason": "..."}` (blocks stop and re-enters the model loop) or `{}`. It does **not** support `injectSteps`.
- **`PostInvocation` hook:** receives `invocationNum`, `initialNumSteps`, `transcriptPath`, `conversationId`, `cwd`. Stdout accepts `{"injectSteps": [...], "terminationBehavior": "" | "force_continue"}`, but fires after **every** tool-call round and requires debouncing.
- Post-turn stale-checkpoint enforcement therefore remains scoped to `#18` (`RHA-04` empirical spike + `RHA-05` implementation).
