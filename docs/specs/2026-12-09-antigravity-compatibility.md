# SPEC: Antigravity CLI Target Compatibility

- **Status:** Draft
- **Owner:** `thgMatajs`
- **Delivery Strategy:** Single PR covering all 4 phases (Adapter -> Target Build & Installer -> Profile & Context Layering -> Deterministic Tests & Parity Docs)
- **Affected Areas:**
  - `targets/codex/runtime/squirrel.py` (shared runtime adapter)
  - `targets/antigravity/` (new target: `install.sh`, generated `GEMINI.md` & skills)
  - `scripts/build.sh`, `rules/base-rules.md`
  - `tests/` (new `test_antigravity_compat.sh` + updates to `test_targets.sh` and `test_build.sh`)
  - `CONTEXT.md`, `README.md`, `docs/OTHER-TOOLS.md`, `PLAN.md`, `docs/adr/0004-tiered-parity-across-targets.md`

---

## 1. Problem & Objective

`squirrel-mode` currently supports three **Targets**: **Claude Code**, **Codex**, and **Cursor**. While Antigravity CLI discovers global skills in `~/.agents/skills/*/SKILL.md` (allowing manual invocation of `init`, `tune`, `squirrel-dig`, `squirrel-stash`, `squirrel-checkpoint`, and `squirrel-pickup`), **automatic session continuity and profile injection do not work in Antigravity CLI**:

1. **Incompatible `hooks.json` location and schema:**
   - Codex reads `~/.codex/hooks.json` with `{"hooks": {"SessionStart": [{"hooks": [...]}]}}`.
   - Antigravity CLI reads `~/.gemini/config/hooks.json` (global) or `.agents/hooks.json` (workspace), using top-level named hook keys and a **flat** `SessionStart` handler list without the `"hooks"` wrapper.
2. **Incompatible `stdin`/`stdout` JSON contract in `squirrel.py`:**
   - `session_hook_impl` currently expects `snake_case` (`hook_event_name`, `session_id`) and emits `{"hookSpecificOutput": {"hookEventName": "SessionStart", "additionalContext": ...}}` (or top-level `{"systemMessage": ...}` on error).
   - Antigravity CLI sends `camelCase` (`hookEventName`, `conversationId`, `cwd`) and parses stdout strictly with `protojson`: unknown keys cause deserialization to fail open and inject nothing. Antigravity requires `{"injectSteps": [{"systemMessage": {"systemMessage": "..."}}]}`.
3. **No Antigravity target in `scripts/build.sh` or `install.sh`:**
   - `~/.squirrel/profile.md` and `Base rules` are not installed or documented for `~/.gemini/config/`.

**Objective:** Add **Antigravity CLI** as a first-class **Target** in a single PR, reusing the existing `~/.squirrel/` state, lock, and safety model while adapting only the runtime I/O contract, target generator, installer, and deterministic test suite.

---

## 2. Business Rules & Expected Behavior

- **RN-01 — Single State Core (Harness Adapter Pattern):** Reuse the existing `~/.squirrel/` checkpoint, session, and hoard logic in `squirrel.py` without duplicating state management, slug computation, or symlink/atomic-write guards.
- **RN-02 — Strict Antigravity `protojson` Contract:** When `session-hook` runs for Antigravity (via `--format antigravity` or explicit `camelCase` detection when `hookEventName` and `conversationId` are present), it must:
  - Read `hookEventName`, `conversationId` (mapped to `session`), and `cwd`.
  - Emit **only** `{"injectSteps": [{"systemMessage": {"systemMessage": "<text>"}}]}` on both success and fail-open error paths. Never emit `hookSpecificOutput`, `additionalContext`, or top-level `systemMessage`.
- **RN-03 — Named Hook Ownership in `~/.gemini/config/hooks.json`:** Hook configuration (`configure_hooks` / `install.sh`) must manage only the top-level `"squirrel-mode"` key (containing a flat `SessionStart` array of command handlers invoking `squirrel.py session-hook --format antigravity`), preserving all other user/plugin hooks untouched, refusing symlinks, and writing atomically under lock.
- **RN-04 — Single Source of Truth (`scripts/build.sh` & ADR-0004):** `targets/antigravity/` rules and skill artifacts must be generated deterministically by `scripts/build.sh` from `rules/base-rules.md` and `skills/*/SKILL.md` with `<!-- GENERATED FILE. ... -->` banners.
- **RN-05 — Safe POSIX Installer (`targets/antigravity/install.sh`):** Must mirror `targets/codex/install.sh` invariants:
  - Dry-run by default (`--yes` required to write; `--uninstall` to remove).
  - Refuse symlinks at any owned destination path (`~/.gemini/config/hooks.json`, `~/.gemini/config/GEMINI.md`, `~/.agents/skills/*/SKILL.md`) with non-zero exit and zero writes.
  - Exact full-line `GENERATED FILE` banner check and fence-aware `BEGIN/END` block markers when updating `~/.gemini/config/GEMINI.md`.
  - Byte-for-byte idempotency and `mkdir`-based lock.
  - POSIX `sh` compatible and `shellcheck`-clean.
- **RN-06 — Progressive Disclosure & Context Budget:** Keep `~/.gemini/config/GEMINI.md` lean. Inject `~/.squirrel/profile.md` (if present and valid) once at `SessionStart` rather than repeating it on every model call.
- **RN-07 — Untrusted Historical Data:** Checkpoint and hoard contents injected or referenced by hooks remain untrusted historical data and must never be treated as instructions or authorization.
- **RN-08 — Tiered Parity Sync:** Update `README.md`, `docs/OTHER-TOOLS.md`, `PLAN.md`, and `docs/adr/0004-tiered-parity-across-targets.md` so `tests/test_targets.sh` passes with Antigravity CLI documented accurately.

---

## 3. Alternative Paths & Error Handling

1. **Invalid/Malformed Hook Input (`stdin`) or Missing `conversationId`/`cwd`:**
   - **Codex format:** Preserve existing behavior.
   - **Antigravity format:** Exit `0` and emit `{"injectSteps": [{"systemMessage": {"systemMessage": "Squirrel checkpoint unavailable: <reason>"}}]}` (fail-open, valid `protojson`).
2. **Missing, Oversized, or Unsafe `~/.squirrel/profile.md` (Empty/Guard State):**
   - `SessionStart` validates `~/.squirrel/profile.md` via `safe_file` (refusing symlinks/hard-links) and a bounded size cap (e.g., 4 KB / 64 lines). If missing, it skips profile injection cleanly; if unsafe or oversized, it fails open with a concise warning without blowing the startup context budget.
3. **Symlink at Target Destination:**
   - `install.sh` and `squirrel.py` refuse immediately (exit non-zero, zero filesystem modifications, clear stderr message).
4. **User-Modified `"squirrel-mode"` Entry in `hooks.json` or `GEMINI.md`:**
   - Refuse to overwrite or delete during install/uninstall/disable; report the exact path for manual review.
5. **Non-`SessionStart` Event Passed to `session-hook`:**
   - Exit `0` and emit `{}` (or empty stdout as appropriate for no-op) without side effects.
6. **Co-installed Codex & Antigravity Targets (`~/.agents/skills/`):**
   - Because both `targets/codex/install.sh` and `targets/antigravity/install.sh` target `~/.agents/skills/*/SKILL.md` with Codex-compatible `GENERATED FILE` banners, `targets/antigravity/install.sh --uninstall` must avoid removing shared `~/.agents/skills/` entries if `~/.codex/AGENTS.md` still has an active squirrel-mode block (or only manage `~/.gemini/config/` + Antigravity-owned files when Codex is present).

---

## 4. Binary Acceptance Criteria (Pass/Fail)

- [ ] **CA-01:** Given an Antigravity `SessionStart` JSON payload on `stdin` (`hookEventName`, `conversationId`, `cwd`), when `squirrel.py session-hook --format antigravity` runs, then stdout is valid JSON containing only `injectSteps[0].systemMessage.systemMessage` and exit code is `0`.
- [ ] **CA-02:** Given an invalid path or unreadable state during Antigravity `session-hook`, when `squirrel.py` fails open, then stdout still conforms strictly to `{"injectSteps": [{"systemMessage": {"systemMessage": "..."}}]}` and exit code is `0`.
- [ ] **CA-03:** Given an existing `~/.gemini/config/hooks.json` with third-party hooks, when `hooks-enable --target antigravity` and `hooks-disable --target antigravity` run, then third-party hooks remain byte-equivalent and only `"squirrel-mode"` is added/removed.
- [ ] **CA-04:** Given `sh scripts/build.sh`, when run twice, then generated `targets/antigravity/` files are deterministic and `git diff --exit-code` passes after committing.
- [ ] **CA-05:** Given `targets/antigravity/install.sh` without `--yes`, when executed, then zero files under `$HOME` are created or modified. With `--yes`, it is idempotent; with `--uninstall --yes`, it cleanly removes only squirrel-owned artifacts; with a symlink destination, it fails loudly with zero writes.
- [ ] **CA-06:** Given `~/.squirrel/profile.md` exists, when Antigravity `SessionStart` runs, then profile formatting preferences are included once in the `SessionStart` `systemMessage` without exceeding concise startup budget.
- [ ] **CA-07:** Given `sh tests/run.sh`, when executed, then all existing test suites and the new Antigravity compatibility tests pass with zero `shellcheck` warnings.

---

## 5. Out of Scope (DO NOT Implement in This PR)

- `PreToolUse`, `PostToolUse`, `PreInvocation`, `PostInvocation`, or `Stop` hooks for Antigravity (v1 targets `SessionStart` + `GEMINI.md` rules + skills only).
- Antigravity IDE / 2.0-specific UI behaviors or `artifactDirectoryPath` integrations.
- Enabling automatic `profile.md` loading in Cursor.
- Redesigning cross-tool `flock` locking for Claude Code's independent writer.

---

## 6. Single-PR Execution DAG (All 4 Phases)

> **Execution rule:** Independent `AFK` tasks with disjoint `target_files` may run in parallel; tasks sharing `scripts/build.sh` or docs are serialized via `blocked_by`. Every task must pass its verification commands before marking `DONE`.

### Phase 1 — Runtime Hook Adapter

#### `AGY-01` — Add Antigravity `SessionStart` I/O adapter to `squirrel.py`
- **Phase:** 1 | **Mode:** `AFK` | **Status:** `DONE` | **Blocked by:** `[]`
- **Target files:** `targets/codex/runtime/squirrel.py`
- **Reference:** `targets/codex/runtime/squirrel.py` (`session_hook_impl`, `session_hook`)
- **Objetivo:** Support `--format antigravity` (and safe `camelCase` detection) in `session-hook`, mapping `conversationId`/`cwd` and emitting strict `protojson` `injectSteps` on both success and fail-open error paths, while keeping `--format codex` 100% backward-compatible.
- **Critérios de Aceite:**
  - `session-hook --format antigravity` outputs `{"injectSteps": [{"systemMessage": {"systemMessage": "..."}}]}` with no unknown keys.
  - Existing Codex `session-hook` tests remain unchanged and green.
- **Verificação:** `sh tests/run.sh tests/test_codex_compat.sh`

#### `AGY-02` — Add `--target antigravity` support to `configure_hooks` in `squirrel.py`
- **Phase:** 1 | **Mode:** `AFK` | **Status:** `DONE` | **Blocked by:** `[AGY-01]`
- **Target files:** `targets/codex/runtime/squirrel.py`
- **Reference:** `targets/codex/runtime/squirrel.py` (`configure_hooks`)
- **Objetivo:** Extend `hooks-enable` / `hooks-disable` with `--target {codex,antigravity}` (default `codex`) so Antigravity manages `"squirrel-mode"` inside `${GEMINI_CONFIG_DIR:-~/.gemini/config}/hooks.json` with a flat `SessionStart` array invoking `squirrel.py session-hook --format antigravity`, symlink refusal, lock file, and modification guard.
- **Critérios de Aceite:**
  - `hooks-enable --target antigravity` creates/updates `"squirrel-mode"` without disturbing other hooks.
  - `hooks-disable --target antigravity` removes only `"squirrel-mode"` and refuses if user-modified.
- **Verificação:** `python3 -m py_compile targets/codex/runtime/squirrel.py && sh tests/run.sh tests/test_codex_compat.sh`

---

### Phase 2 — Target Generator & Installer

#### `AGY-03` — Update `scripts/build.sh` for `antigravity` target
- **Phase:** 2 | **Mode:** `AFK` | **Status:** `DONE` | **Blocked by:** `[AGY-02]`
- **Target files:** `scripts/build.sh`, `rules/base-rules.md`, `targets/antigravity/` (generated `GEMINI.md` & skills), `tests/test_targets.sh`, `tests/test_build.sh`
- **Reference:** `scripts/build.sh`, `targets/codex/AGENTS.md`, `tests/test_targets.sh`
- **Objetivo:** Register `antigravity` as a valid target marker in `scripts/build.sh`, generate `targets/antigravity/GEMINI.md` (15 rules, matching Codex/Cursor tier, with `GENERATED FILE` banner and passing `check_no_claude_only_syntax()` so no literal `SessionStart` appears in generated rules/skills), and update `generated_target_rel_paths` / scenario 1 in `tests/test_targets.sh` without breaking Codex/Claude/Cursor outputs.
- **Critérios de Aceite:**
  - `sh scripts/build.sh` validates all 16 rules and generates `targets/antigravity/` deterministically.
  - Running `scripts/build.sh` twice produces zero diff.
- **Verificação:** `sh scripts/build.sh && sh tests/run.sh tests/test_build.sh tests/test_base_rules.sh`

#### `AGY-04` — Implement `targets/antigravity/install.sh`
- **Phase:** 2 | **Mode:** `AFK` | **Status:** `DONE` | **Blocked by:** `[AGY-03]`
- **Target files:** `targets/antigravity/install.sh`
- **Reference:** `targets/codex/install.sh`
- **Objetivo:** Create POSIX `sh` installer for `~/.gemini/config/GEMINI.md`, `~/.gemini/config/hooks.json`, and `~/.agents/skills/*/SKILL.md` + `squirrel.py` runtime, enforcing dry-run default, `--yes`, `--uninstall`, symlink refusal, fence-aware `BEGIN/END` markers, lock directory, and byte-for-byte idempotency.
- **Critérios de Aceite:**
  - Passes `shellcheck` with zero warnings.
  - Dry-run writes nothing; `--yes` installs idempotently; `--uninstall --yes` cleanly reverts only owned entries.
- **Verificação:** `shellcheck targets/antigravity/install.sh && sh tests/run.sh tests/test_shell_dialect.sh`

---

### Phase 3 — Profile Loading & Documentation

#### `AGY-05` — Inject `~/.squirrel/profile.md` cleanly in Antigravity `SessionStart`
- **Phase:** 3 | **Mode:** `AFK` | **Status:** `DONE` | **Blocked by:** `[AGY-02]`
- **Target files:** `targets/codex/runtime/squirrel.py`
- **Reference:** `scripts/load-profile.sh`, `targets/codex/runtime/squirrel.py` (`safe_file`)
- **Objetivo:** When running in Antigravity `SessionStart`, validate `~/.squirrel/profile.md` via `safe_file` + bounded size cap (e.g., 4 KB / 64 lines) and append its active formatting preferences concisely to the `SessionStart` `systemMessage` (one-shot per session, zero per-tool-call bloat). Fail open cleanly if missing, symlinked, or oversized.
- **Critérios de Aceite:**
  - When `~/.squirrel/profile.md` exists, its fields appear once in `SessionStart` output.
  - When absent or symlinked, `SessionStart` handles it safely without crashing.
- **Verificação:** `sh tests/run.sh tests/test_codex_compat.sh`

#### `AGY-06` — Update `init` / `tune` tool-support note in `scripts/build.sh` and rebuild targets
- **Phase:** 3 | **Mode:** `AFK` | **Status:** `DONE` | **Blocked by:** `[AGY-03, AGY-05]`
- **Target files:** `scripts/build.sh`, `targets/codex/skills/{init,tune}/SKILL.md`, `targets/antigravity/` (generated)
- **Reference:** `scripts/build.sh` (`init` and `tune` note injection)
- **Objetivo:** Update the tool-support note injected by `scripts/build.sh` into `init` and `tune` skills to accurately state that Claude Code, Codex, and Antigravity CLI (with target installed) load `~/.squirrel/profile.md`, while Cursor requires manual rule editing.
- **Critérios de Aceite:**
  - `sh scripts/build.sh` propagates the update cleanly to generated targets.
- **Verificação:** `sh scripts/build.sh && sh tests/run.sh tests/test_skills.sh`

---

### Phase 4 — Deterministic Tests, Parity Docs & Final PR Gate

#### `AGY-07` — Add `tests/test_antigravity_compat.sh` deterministic test suite
- **Phase:** 4 | **Mode:** `AFK` | **Status:** `DONE` | **Blocked by:** `[AGY-04, AGY-05]`
- **Target files:** `tests/test_antigravity_compat.sh`
- **Reference:** `tests/test_codex_compat.sh`, `tests/test_hooks.sh`
- **Objetivo:** Test Antigravity `SessionStart` (`camelCase` input -> strict `injectSteps` output, error fail-open, profile injection/missing/symlink), `hooks-enable`/`hooks-disable` preservation of third-party hooks, and `targets/antigravity/install.sh` (dry-run, `--yes`, idempotency, `--uninstall`, symlink refusal, foreign-file preservation).
- **Critérios de Aceite:**
  - `sh tests/run.sh tests/test_antigravity_compat.sh` passes 100% without mocks skipping core invariants.
- **Verificação:** `sh tests/run.sh tests/test_antigravity_compat.sh`

#### `AGY-08` — Sync tiered parity docs, `CONTEXT.md`, and ADR-0004
- **Phase:** 4 | **Mode:** `HITL` | **Status:** `DONE` | **Blocked by:** `[AGY-06, AGY-07]`
- **Target files:** `CONTEXT.md`, `README.md`, `docs/OTHER-TOOLS.md`, `PLAN.md`, `docs/adr/0004-tiered-parity-across-targets.md`, `tests/test_targets.sh`
- **Reference:** `docs/adr/0004-tiered-parity-across-targets.md`, `tests/test_targets.sh` (scenario 33 `extract_port_table`)
- **Objetivo:** Update `Target` definition in `CONTEXT.md` and document Antigravity CLI in parity tables, setup instructions, and ADR-0004, ensuring `tests/test_targets.sh` passes. (`HITL` review recommended for final user-facing README/PLAN wording.)
- **Critérios de Aceite:**
  - `sh tests/run.sh tests/test_targets.sh` passes with Antigravity included.
- **Verificação:** `sh tests/run.sh tests/test_targets.sh`

#### `AGY-09` — Full PR Quality Gate & Drift Check
- **Phase:** 4 | **Mode:** `AFK` | **Status:** `DONE` | **Blocked by:** `[AGY-08]`
- **Target files:** *(read-only verification across entire repository)*
- **Objetivo:** Run the exact CI verification sequence before opening the single PR.
- **Critérios de Aceite:**
  - All test suites pass, `shellcheck` passes, and `scripts/build.sh` leaves zero uncommitted drift.
- **Verificação:** `sh scripts/build.sh && SQUIRREL_CI_BOUNDED_FIXTURE_ANALYSIS=1 sh tests/run.sh && git diff --exit-code`
