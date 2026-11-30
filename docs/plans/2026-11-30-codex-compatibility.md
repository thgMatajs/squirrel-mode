# Codex compatibility: checkpoints and hoard

## Goal

Give Codex explicit, opt-in project continuity and durable hoard commands without claiming lifecycle automation. Preserve the existing four Codex skills and the shared Markdown hoard format.

## Design

- Install four namespaced skills: `squirrel-checkpoint`, `squirrel-pickup`, `squirrel-stash`, and `squirrel-dig`.
- Bundle a Python 3 standard-library helper inside each skill directory. Skills never depend on the source checkout; the helper is copied with the skill and owns path validation, identity, atomic writes, locking, and search.
- Identify Git projects by the canonical Git common directory, so subdirectories and worktrees share state. For non-Git directories, use their canonical directory path. Hash that explicit identity into one machine-local `~/.squirrel/checkpoints/codex-<hash>.md` path.
- Checkpoint writes use a revision compare-and-swap under an exclusive lock, validate regular files/no symlink/no hardlinks, and replace atomically. Missing and stale state are explicit. Checkpoints hold a resume summary, next step, waiting items, unresolved decisions, and pointers to authoritative project trackers.
- Hoard commands reuse `~/.squirrel/hoard/{global,projects/<slug>}` and existing frontmatter. Search is bounded and lists titles only; opening a selected memory is a separate operation. Project slug is derived from the same canonical identity and never falls back to exposing project memories when identity is unavailable.
- Do not store financial amounts or payment state in checkpoints/hoard; point to the project's authoritative database instead.
- Clarify shared rule scope for user-visible replies, and resolve bounded response-rule ambiguities (#4–#6, #10–#11). Do not alter rule precedence where other instructions need to win. #7's `Waiting on` section supports resume; #8's unblocking behavior is operationally useful.

## Files

- `targets/codex/install.sh`: manage new skill directories and bundled helper files through dry-run, install, update, refusal, and uninstall paths.
- `targets/codex/skills/squirrel-{checkpoint,pickup,stash,dig}/SKILL.md`: Codex-specific manual workflows.
- `targets/codex/skills/*/squirrel.py`: bundled standard-library runtime.
- `rules/base-rules.md`, generated target rule files, and `PLAN.md`: response rule clarifications.
- `docs/OTHER-TOOLS.md`, `README.md`: capability and Python prerequisite disclosures.
- `tests/test_codex_runtime.py`, `tests/test_targets.sh`, `tests/test_skills.sh`, and `tests/test_base_rules.sh`: behavioral and install coverage.

## Acceptance

- Same Git repo root, subdirectory, and linked worktree resolve to one identity; distinct repos and non-Git paths do not collide.
- Missing state, stale state, invalid paths, symlinks, hardlinks, changed revisions, lock contention, and interrupted writes fail clearly and preserve existing data.
- A new session can read a checkpoint without chat history. Checkpoints never fabricate state.
- Search defaults to global plus only the identified current project; it returns bounded title/snippet results. Selected reads update use metadata safely.
- Installer dry-run writes nothing; install copies every runtime file; update changes only owned files; foreign collisions are preserved and reported; uninstall removes only owned files and leaves data under `~/.squirrel/` untouched.
- Existing suite remains green without removing or relaxing safety assertions. Codex smoke procedure states limitations and manual invocation steps.

## Risks

- Codex does not provide a verified always-on lifecycle guarantee for this workflow; all state operations are explicit skill invocations.
- Python 3 is an additional runtime requirement for the new skills; existing test infrastructure already requires Python 3, but the product documentation must state the new runtime dependency.
- Compare-and-swap prevents silent lost updates, but users must resolve an explicit conflict rather than expecting automatic merge of two checkpoint edits.
