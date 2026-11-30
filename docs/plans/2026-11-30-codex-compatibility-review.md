# Codex compatibility remediation review

Date: 2026-11-30  
Branch: `codex/codex-compatibility`  
Starting implementation: `e8ffb1e`

## Findings resolved

- Added exact `name` frontmatter to all four state skills and verified installed skill names and byte-identical bundled runtimes.
- Restricted memory IDs to filename-safe alphanumeric, underscore, and hyphen characters before target path construction. Rejected metadata control characters and YAML syntax that the shared plain-frontmatter reader cannot safely represent.
- Validated every squirrel-owned directory component from `~/.squirrel` through `hoard`, `projects`, and the selected layer before reads or writes. Regular-file, symlink, and hard-link checks remain enforced.
- Supersession now validates the source under the per-layer lock before creating a new record. A durable journal records the intended two-file transition; the old memory is deactivated before publishing the replacement, replacement creation cannot overwrite a collision, and helper reads/searches/writes recover an interrupted transition before exposing layer data. Revision checks preserve unexpected external edits and retain the journal for manual recovery on conflict.
- Installer preflight classifies each state skill and helper as one pair before any home-directory write. If either member is foreign, install, upgrade, and uninstall preserve both members.
- Added the shared response-scope paragraph to all four generated rules artifacts through the source-driven generator: output style, rules skill, Codex `AGENTS.md`, and Cursor MDC.
- `search --scope project` searches only the current project layer. Explicit reads are read-only and do not mutate `uses`/`last_used`, avoiding cross-client lost updates.
- Git identity handling falls back only for a confirmed non-Git directory. Missing Git and other Git failures are reported. The legacy project slug still uses `cksum` for compatibility.
- Documented project-hoard discovery limits, external command prerequisites, helper locking scope, and supersession recovery. Updated parity documentation and invariant fixtures to reflect the new Codex skills while preserving their failure-proof checks.

## Verification

- Focused Codex runtime/installer suite: 75 passing assertions.
- Target installer and parity suite: 543 passing assertions.
- Repository invariant suite: 187 passing assertions.
- Direct non-Git smoke: identity resolution, project memory write, and project search succeeded.
- Terra reviewed runtime SHA-256 `fbee18fe68331cd6dcbb4e42b29c05c71c98d1ef303ff84c32e1c0c30e11d5fc`; the parent agentic smoke passed three independent fresh Codex chats for checkpoint save/resume and project/global memory isolation.
- Full suite `sh tests/run.sh`: 12 files, 4,538 passing assertions, 0 failures. Final isolated log: `/tmp/squirrel-codex-compat-full-final-4538.log`.

## Remaining boundaries

- The helper requires Python 3.8+, `git`, `cksum`, and Unix `flock` support.
- `flock` coordinates only this Codex helper; Claude Code and external writers do not share it. Atomic publication and revision rechecks reduce races but cannot provide a universal cross-client lock.
- A supersession failure after the old record is deactivated can leave the journal awaiting recovery. The next Codex helper operation attempts recovery; if an unexpected collision or external edit prevents it, the helper stops and retains the journal for manual resolution.
- Project hoard lookup checks the established canonical-root basename+`cksum` path only. Historical subdirectory-specific and worktree-specific hoard paths are neither discovered nor merged.
