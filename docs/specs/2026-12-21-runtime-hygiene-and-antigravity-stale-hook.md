# SPEC & Spike Note: Runtime Hygiene & Antigravity Stale Hook (#18)

- **Status:** Implemented
- **Issue:** `#18`
- **Affected Areas:**
  - `targets/codex/runtime/squirrel.py` (`resolve_max_age_days`, `validate_session_body` skeleton, `session-archive`, Antigravity `PostInvocation` stale-checkpoint hook, `hooks.json` v1→v2 migration)
  - `targets/antigravity/install.sh` (usage/header sync for `SessionStart` + `PostInvocation`)
  - `tests/test_codex_compat.sh`, `tests/test_antigravity_compat.sh`
  - `docs/OTHER-TOOLS.md`, `README.md`

---

## 1. Capability Spike (`RHA-04`) — Verified Result

- **Environment:** macOS (Apple Silicon), `agy` CLI `1.6.1`.
- **Method:** Created a disposable workspace (`/tmp/agy18-spike`) with `.agents/hooks.json` registering command probes for `PostInvocation` and `Stop`, then ran non-interactive turns (`agy --effort low --disable-slash-commands --print-timeout 45s -p "Read hello.txt using read_file and reply with its exact content."`).
- **Observed `Stop` Contract:**
  - Payload keys: `artifactDirectoryPath`, `continuationActive`, `conversationId`, `cwd`, `error`, `executionNum`, `fullyIdle`, `hookEventName`, `lastUserInput`, `modelName`, `rootConversationId`, `terminationReason`, `transcriptPath`, `workspacePaths`.
  - Returning `{"decision": "continue", "reason": "..."}` on `executionNum: 0` (`continuationActive: false`, `terminationReason: "NO_TOOL_CALL"`) forced a second LLM invocation (`executionNum: 1`, `continuationActive: true`).
  - `Stop` does **not** accept `injectSteps`; it cannot deliver a passive, non-blocking reminder without spending an extra model call.
- **Observed `PostInvocation` Contract:**
  - Payload keys: `artifactDirectoryPath`, `conversationId`, `cwd`, `hookEventName`, `initialNumSteps`, `invocationNum`, `lastUserInput`, `modelName`, `rootConversationId`, `transcriptPath`, `workspacePaths`.
  - `transcriptPath` points to `transcript_full.jsonl` and is **already flushed** when `PostInvocation` runs.
  - Intermediate tool round (`invocationNum: 0`): last JSONL step is `type: "GENERIC"` (tool result after `PLANNER_RESPONSE` with `tool_calls`). Returning `{}` emits nothing.
  - End-of-turn round (`invocationNum: 1`): last JSONL step is `type: "PLANNER_RESPONSE"` with no `tool_calls` and non-empty `content`. Returning `{"injectSteps": [{"systemMessage": {"systemMessage": "..."}}], "terminationBehavior": ""}` appends a passive `SYSTEM_MESSAGE` step into the trajectory with **zero extra LLM calls** and does not re-trigger `PostInvocation`.
  - `PostInvocation` runs outside the terminal sandbox and reads `transcript_full.jsonl` without expanding `~/.gemini/antigravity-cli/settings.json`'s 2-entry allowlist.

---

## 2. Design Decisions Applied

1. **Antigravity Stale Hook (`PostInvocation`):**
   - Uses a 64 KB tail fast-path on `transcript_full.jsonl` before calling `project_identity()` (`git rev-parse`) or scanning history, keeping intermediate rounds subprocess-free.
   - Scans only the current turn (since the last `USER_INPUT`) for meaningful state-changing tools (`write_file`, `edit_file`, `run_command` matching `git commit`/`merge`/`push`/`mv`/`rm`, `send_message`, `invoke_subagent`), ignoring checkpoint writes and `squirrel.py session-write`.
   - Fails open silently (`{}`) on unreadable/symlinked transcripts, schema drift, or missing fields.
   - Deduplicates by checking whether the reminder string was already injected in the current turn (no extra state file on disk).
   - `_configure_antigravity_hooks` accepts both `v1` (`SessionStart`-only) and `v2` (`SessionStart` + `PostInvocation`) as legitimately owned shapes, migrating `v1`→`v2` cleanly while still failing closed on manual edits.
2. **Profile `checkpoint_max_age_days` Precedence (`squirrel.py`):**
   - Precedence: `--max-age-days` CLI > `SQUIRREL_CHECKPOINT_MAX_AGE_DAYS` > `~/.squirrel/profile.md` > `14`.
   - Strictly validates positive ASCII integers (`>= 1`) because `squirrel.py` compares exact seconds (`age > max_age_days * 86400`), preventing `0` from treating every active checkpoint as expired/archivable.
   - Note on Claude Code drift: `scripts/load-profile.sh` still accepts `0` via `find -mtime +0` (`> 24h`); `squirrel.py` read commands fail open to the next layer/`14` on invalid/unreadable values (including sandbox-blocked `profile.md`), while `session-archive` fails closed on explicit invalid values.
3. **Safe Archiving (`session-archive`):**
   - Dry-run by default is strictly read-only (`safe_owned_tree(..., create=False)`, creating no `archive/` or lock files).
   - With `--yes`, pre-validates all candidates for symlinks/hard-links before writing, acquires each session's `<session>.md.lock` (matching `session-write`), revalidates `mtime` under lock, and moves via `os.link` + `os.unlink` + `fsync` with `<session>.<mtime>.md` collision disambiguation.
