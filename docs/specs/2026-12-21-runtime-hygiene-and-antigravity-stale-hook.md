# SPEC & Spike Note: Runtime Hygiene & Antigravity Stale Hook (#18)

- **Status:** Implemented
- **Issue:** `#18`
- **Affected Areas:**
  - `targets/codex/runtime/squirrel.py` (`resolve_max_age_days`, `validate_session_body` skeleton, `session-archive`, Antigravity `PostInvocation` stale-checkpoint hook, `hooks.json` v1→v2 migration)
  - `targets/antigravity/install.sh` (usage/header sync for `SessionStart` + `PostInvocation`)
  - `tests/test_codex_compat.sh`, `tests/test_antigravity_compat.sh`
  - `docs/OTHER-TOOLS.md`, `README.md`, `PLAN.md`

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
   - Opens `transcript_full.jsonl` once with `O_RDONLY | O_NOFOLLOW` + `fstat` (`S_ISREG`, `st_nlink == 1`) and uses a reverse 64 KB block fast-path (bounded to 16 MB) before calling `project_identity()` (`git rev-parse`) or scanning history, keeping intermediate rounds subprocess-free.
   - Evaluates only the current turn (since the last `USER_INPUT`, bounded to the trailing 16 MB) for Antigravity state-changing tools (`write_file`, `edit_file`, `run_command` invoking `git commit`/`merge`/`push` or `mv`/`rm` parsed via `shlex`, `send_message`, `invoke_subagent`), ignoring checkpoint writes under canonical `$HOME/.squirrel/checkpoints/` and verifying that `squirrel.py session-write` targets the active `--session`/`--cwd` and does not fail in its `GENERIC` tool result.
   - Fails open silently (`{}`) on unreadable/symlinked/hard-linked transcripts, schema drift, or missing fields.
   - Deduplicates by checking for a `SYSTEM_SDK` `SYSTEM_MESSAGE` containing the injected `PostInvocation` reminder envelope in the current turn (no extra deduplication file on disk).
   - `_configure_antigravity_hooks` accepts both `v1` (`SessionStart`-only) and `v2` (`SessionStart` + `PostInvocation`) as legitimately owned shapes, migrating `v1`→`v2` cleanly while still failing closed on manual edits; `hooks-enable`/`hooks-disable`/`sandbox-allow`/`sandbox-revoke` accept `--runtime-path` so uninstall via bundled runtime still resolves the installed path safely.
2. **Profile `checkpoint_max_age_days` Precedence (`squirrel.py`):**
   - Precedence: `--max-age-days` CLI > `SQUIRREL_CHECKPOINT_MAX_AGE_DAYS` > `~/.squirrel/profile.md` > `14`.
   - Strictly validates positive ASCII integers (`>= 1`, guarding Python 3.11+ `int()` digit limits) because `squirrel.py` compares exact seconds (`age > max_age_days * 86400`), preventing `0` from treating every active checkpoint as expired/archivable; ignores fenced code blocks and rejects duplicate keys under `fail_closed=True`.
   - Detail on Claude Code drift: `scripts/load-profile.sh` accepts `0` via `find -mtime +0` (`> 24h`), has no 4 KB / 64-line cap in `resolve_checkpoint_max_age_days()`, and requires no whitespace before `:`; `squirrel.py` enforces 4 KB / 64-line caps, fails open to the next layer/`14` on read commands (including sandbox-blocked `profile.md`), and fails closed on `session-archive` with guidance to pass `--max-age-days` or `SQUIRREL_CHECKPOINT_MAX_AGE_DAYS`.
3. **Safe Archiving (`session-archive`):**
   - Dry-run by default is strictly read-only (`safe_owned_tree(..., create=False)`, creating no `archive/` or lock files).
   - Scans up to 500 matching `.md` files (within a 5,000 total-entry anti-DoS cap so persistent `.md.lock` files do not prematurely starve checkpoints), sorted deterministically.
   - With `--yes`, pre-validates all source `.md` files, their `.md.lock` paths, and `archive/` destinations for symlinks/hard-links before any write; under per-session `<session>.md.lock`, revalidates `mtime` and copies via temp + `fsync` + `os.utime` + `os.link(temp, candidate)` + `fsync(archive_dir)` + `os.unlink(item)` + `fsync(directory)` (no-clobber, origin `st_nlink` stays `1`), with `<session>.<int(mtime)>.md` (then `.<seq>.md` for `1..999`) collision disambiguation.
