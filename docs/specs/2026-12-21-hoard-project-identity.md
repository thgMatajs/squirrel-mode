# SPEC: Canonical Hoard Project Identity, Worktrees & Compatibility (#21)

- **Status:** Implemented
- **Issue:** `#21` (Parent: `#20`; foundational contract for `#23`, `#24`, `#25`)
- **Affected Areas:**
  - `targets/codex/runtime/squirrel.py` (`_clean_git_env`, `hoard_project_slug`, `project_layer`, `project_identity`, `hoard-reconcile`)
  - `scripts/load-profile.sh`, `scripts/check-stale-checkpoint.sh` (`project_slug` parity on `LC_ALL=C`, `/`, and Git env isolation)
  - `docs/specs/2026-08-13-hoard-design.md` (§4 Storage), `docs/OTHER-TOOLS.md`, `targets/codex/skills/squirrel-stash/SKILL.md`, `targets/codex/skills/squirrel-dig/SKILL.md`
  - `tests/test_codex_compat.sh`, `tests/test_hooks.sh`, `tests/test_antigravity_compat.sh`, `tests/test_repo_invariants.sh`

---

## 1. Canonical Project Identity Contract

Every target that reads or writes the project layer (`~/.squirrel/hoard/projects/<slug>/`) — Claude Code (`scripts/load-profile.sh` + `scripts/hoard-search.sh`), Codex, and Antigravity CLI (`targets/codex/runtime/squirrel.py`) — resolves the same canonical `<slug>`:

1. **Git discovery environment isolation:** Unset `GIT_DIR`, `GIT_WORK_TREE`, `GIT_COMMON_DIR`, `GIT_INDEX_FILE`, `GIT_OBJECT_DIRECTORY`, `GIT_ALTERNATE_OBJECT_DIRECTORIES`, `GIT_CEILING_DIRECTORIES`, `GIT_DISCOVERY_ACROSS_FILESYSTEM`, and `GIT_NAMESPACE` before invoking Git so ambient repository-discovery overrides cannot redirect or fragment project identity across repositories. (Global Git config env overrides such as `GIT_CONFIG_PARAMETERS` are not stripped.)
2. **Repository-root resolution:** Run `git -C <canonical_cwd> rev-parse --git-common-dir` (preserving trailing spaces and raw path bytes; stripping only trailing `\r\n`):
   - If the output is relative, resolve it against `<canonical_cwd>`.
   - Canonicalize the common directory (resolving symlinks).
   - If the canonical common directory's basename is `.git`, use its parent directory (the main repository root). Otherwise (bare repositories, `git init --separate-git-dir` whose directory basename is not `.git`, and Git submodules whose common dir is `.../.git/modules/<name>`), use the canonical common directory itself.
   - Result: main checkouts, nested subdirectories, linked worktrees, subdirectories inside linked worktrees, and symlinked paths to any of them resolve to the **same canonical root**.
3. **Non-Git fallback & subdirectories:**
   - Outside a Git repository (`not a git repository` / `not a git work tree`), fall back to the canonical `cwd` (`cd -P && pwd -P` / `Path.resolve(strict=True)`).
   - Because non-Git directories have no repository boundary, a subdirectory outside Git resolves to its own canonical directory path.
4. **Slug derivation (`<safe_base>-<cksum>`):**
   - If the canonical root is `/`, `<safe_base>` is `root`. Otherwise sanitize the canonical root's basename byte-wise under `LC_ALL=C` (`[^A-Za-z0-9._-]` → `-`, matching `LC_ALL=C tr -c 'A-Za-z0-9._-' '-'`). (Known POSIX shell limit: command substitution `$(basename ...)` strips trailing newlines from directory basenames containing trailing `\n`, whereas Python `Path.name` preserves them.)
   - Compute `<cksum>` over the full canonical root path bytes with POSIX `cksum` (`scripts/load-profile.sh` and `scripts/check-stale-checkpoint.sh` keep their POSIX `od`/`awk` fallback when `cksum` is absent).
   - Hashing the full canonical path makes distinct repositories sharing a basename (e.g., `/work/a/app` and `/work/b/app`) collision-resistant via POSIX `cksum` (32-bit CRC).
5. **Documented asymmetry when `git` is unavailable or fails unexpectedly:**
   - **Claude Code (`scripts/load-profile.sh`, `scripts/check-stale-checkpoint.sh`):** Fails open to canonical `cwd` so `SessionStart` / `Stop` hooks never block a session.
   - **Codex & Antigravity (`targets/codex/runtime/squirrel.py`):** Fails closed (`StateError`, exit `2`) when `git` or `cksum` is unavailable or Git exits with an unexpected error (e.g., dubious ownership), preventing silent fragmentation into a worktree-specific hoard directory. `squirrel-dig` falls back to searching `global` only and reports that no project layer was queried.

---

## 2. Migration & Compatibility Strategy

- **Path compatibility and intentional edge-case changes:**
  - For all ASCII repository/directory paths (excluding `/`), the hoard retains the exact existing `~/.squirrel/hoard/projects/<safe_base>-<cksum>/` path and plain Markdown frontmatter format, with zero path migration required. Checkpoints in `squirrel.py` retain their separate `codex-v1/` and `codex-sessions-v1/` SHA-256 layout (with the same 9-variable Git env isolation fix).
  - Standardizing byte-wise `LC_ALL=C` sanitization and `/` → `root` intentionally changes the slug for **non-ASCII basenames previously created under a UTF-8 locale** (e.g., `projeto-a--o-<crc>` → `projeto-a----o-<crc>`) and for **`/`** (`--<crc>` → `root-<crc>`).
  - Because `project_slug()` is shared by `scripts/load-profile.sh` and `scripts/check-stale-checkpoint.sh`, that same edge-case slug change also applies to Claude Code's `~/.squirrel/checkpoints/<slug>/` (and legacy flat `<slug>.md`). `squirrel.py hoard-reconcile` discovers and copies **hoard** memories (`~/.squirrel/hoard/projects/`) only — it does **not** migrate Claude Code checkpoints under `~/.squirrel/checkpoints/`. Orphaned pre-change checkpoint directories become subject to `prune_other_project_checkpoints` in `scripts/load-profile.sh`, which prunes only files older than 30 days beyond the 10 newest in each directory (and removes a directory via `rmdir` only once empty).
  - For Claude Code-only users who do not install Codex or Antigravity skills, legacy hoard directories can still be reconciled either by running `python3 targets/codex/runtime/squirrel.py hoard-reconcile --cwd "$PWD"` (dry-run; add `--yes` after review) from a checkout of `squirrel-mode`, or by copying non-conflicting `*.md` files manually from `~/.squirrel/hoard/projects/<old-slug>/` into `~/.squirrel/hoard/projects/<canonical-slug>/`.
  - No automatic rename, merge, or deletion is ever performed on existing directories.
- **Deterministic legacy discovery (`squirrel.py hoard-reconcile --cwd <dir>`):**
  - Dry-run by default and strictly read-only (creates no directories or lock files).
  - Computes candidate legacy slugs exclusively from deterministic sources for the current project — never by scanning `~/.squirrel/hoard/projects/` or matching by basename:
    1. Non-canonical absolute `cwd` (pre-symlink) when distinct from canonical `cwd` and canonical root and when `canonical(Path(raw_abs)) == canonical_cwd` (preventing symlink + `..` paths from pulling unrelated directories).
    2. Canonical `cwd` when distinct from canonical root.
    3. Ancestor subdirectories between canonical `cwd` and the active checkout root (`git rev-parse --show-toplevel`, falling back to canonical root for bare repos), covering main checkouts, linked worktrees, Git submodules, and `--separate-git-dir` checkouts.
    4. Attached live linked worktree paths from `git -C <canonical_root> worktree list --porcelain -z` (with fallback to `--porcelain` on Git < 2.36; preserving trailing spaces, both raw and canonical paths, with the 9 Git discovery env vars stripped), discarding `prunable` stanzas and verifying each existing worktree path still resolves back to `<canonical_root>`.
    5. Pre-`LC_ALL=C` char-wise UTF-8 basename variants (when a candidate or canonical basename contains non-ASCII characters) and `--<cksum>` (when canonical root is `/`).
  - **Explicit limit:** Pruned/deleted worktrees and unvisited sibling subdirectories are not discoverable without basename guessing, which is forbidden because basename guessing risks cross-repository contamination.
- **Reviewable copy-only reconciliation (`squirrel.py hoard-reconcile --cwd <dir> --yes`):**
  - Bounds scanning in streaming order to `5,000` directory entries per candidate, `500` Markdown files globally across all candidates (`truncated: true` when hit), and `1 MiB` per file (`MAX_HOARD_FILE_BYTES`).
  - Pre-validates matching legacy directories, scanned `*.md` files, lock paths, and colliding destination targets against symlinks, hard-links, non-regular files (opened with `O_RDONLY | O_NOFOLLOW | O_NONBLOCK`), oversized files, and pending `.codex-supersession.json` journals before writing anything.
  - Acquires `.codex-write.lock` on the destination and participating legacy directories in sorted path order, re-validates directory ownership and pending journals, verifies each source file's SHA-256 still matches pre-validation (skipping concurrent source modifications as `changed`), and copies regular `*.md` files into `projects/<canonical_slug>/` via `atomic_create()` (`0o600`, `os.link`, `fsync` directory), handling concurrent external `FileExistsError` without aborting mid-run.
  - Filename collisions are classified by SHA-256: identical content is skipped idempotently (`identical`); differing content is reported in `conflicts` with `conflict_scope` (`"destination"` or `"legacy-candidate"`), hashes, and never overwritten.
  - Legacy `*.md` source files are never modified or deleted (`source_preserved: true`; `--yes` may create/acquire `.codex-write.lock` inside participating layers to coordinate with concurrent helper writes).

---

## 3. Foundational Invariant for Downstream Issues (`#23`, `#24`, `#25`)

- **Canonical scope resolution always precedes retrieval and deduplication.**
- Normal reads, writes, retrieval, and deduplication operate exclusively on `global/` or `projects/<canonical_slug>/`. Legacy directories are visible only to `hoard-reconcile` and are never silently merged into search results or deduplication passes.
- Out of scope for `#21`: Q&A capture and inbox candidates (`#23`), retrieval triggers and ranking changes (`#24`), end-to-end eval harness (`#25`), Claude Code checkpoint migration for non-ASCII/`/` renames, and automatic deletion of legacy directories.
