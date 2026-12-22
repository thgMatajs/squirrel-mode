# SPEC: Global Behavior Rules Separate from Hoard Memories (#22)

- **Status:** Implemented
- **Issue:** `#22` (Parent: `#20`; builds on `#21` / PR `#28`; unblocks `#24` and `#25`)
- **Affected Areas:**
  - `targets/codex/runtime/squirrel.py` (`global-rules <list|show|add|edit|remove|lint>`, `session-hook` injection for Codex/Antigravity, `opencode-enable` / `opencode-disable`)
  - `scripts/load-profile.sh` (`SessionStart`-only whole-block fail-open injection, `SQUIRREL_RESERVED_LINE_PREFIXES`, `neutralise_forged_lines`, `Global rules CLI:` line)
  - `scripts/build.sh` and generated target artifacts (`targets/codex/AGENTS.md`, `targets/cursor/squirrel-mode.mdc`, `targets/antigravity/GEMINI.md`)
  - `targets/codex/install.sh`, `targets/antigravity/install.sh` (OpenCode cleanup on uninstall)
  - `README.md`, `docs/OTHER-TOOLS.md`, `CONTEXT.md`, `docs/adr/0004-tiered-parity-across-targets.md`
  - `skills/stash/SKILL.md`, `skills/dig/SKILL.md`, `targets/codex/skills/squirrel-stash/SKILL.md`, `targets/codex/skills/squirrel-dig/SKILL.md`
  - `evals/global-rules/` (`DESIGN.md`, `rules-fixture.md`, `prompts.txt`, `grade.py`, `mutation-check.py`, `run.sh`)
  - `tests/test_global_rules.sh` (deterministic contract, security, multi-project/worktree, and 5-target tests)

---

## 1. Architectural Separation & Precedence

A permanent instruction governing how the assistant works (e.g., checking authoritative sources before answering factual questions, separating fact from inference, stating when no evidence was found) is **not** a project memory and **not** a response-shape profile field.

| Layer | Path | Purpose | Loading |
| --- | --- | --- | --- |
| Base rules & profile | `rules/base-rules.md`, `~/.squirrel/profile.md` | Response *shape* calibration | Output style / target file / startup hook |
| **Global behavior rules** | `~/.squirrel/global-rules.md` | Permanent cross-project *working* preferences approved by the user | Deterministic startup injection (never hoard search) |
| Hoard memories | `~/.squirrel/hoard/{global,projects/<slug>}/` | Factual/episodic recall | Explicit `dig` / `search` only |

No hoard frontmatter field is ever treated as a global prompt or injected automatically.

### Explicit 4-Layer Precedence (emitted in injection framing)

1. **Harness & safety:** System and harness safety constraints (including base rule 13 safety override).
2. **Repository & current turn:** Explicit repository instructions (`CLAUDE.md` / `AGENTS.md`) and user instructions in the current turn.
3. **Global behavior & shape:** Global behavior rules (`~/.squirrel/global-rules.md`) alongside response shape/calibration (`rules/base-rules.md`, `~/.squirrel/profile.md`).
4. **Hoard memories:** Factual memories (`~/.squirrel/hoard/{global,projects/<slug>}/`) — strictly verifiable context or hypotheses; they never override layers 1–3.

A project decision or hoard memory never becomes a global behavior rule without explicit user approval and scope review.

---

## 2. Storage Format & Memory Budget (`~/.squirrel/global-rules.md`)

- **Path:** `~/.squirrel/global-rules.md` (mode `0600`, parent `~/.squirrel/` mode `0700`, lock file `~/.squirrel/.global-rules.lock`).
- **Block format:** One Markdown section per rule separated by a single blank line (no mandatory H1 header so 10 maximum-length 2-line rules fit cleanly within 40 lines: `10 * 3 + 9 = 39` lines):

  ```markdown
  ## <id>
  <line 1: concise behavioral rule>
  <line 2 (optional): short technical rationale>
  ```

  - `<id>` must match `^[a-z0-9][a-z0-9_-]{0,47}$` and be unique across the file.
  - Each rule body has `1..2` non-empty lines, no blank lines inside a block, no control, format, or line-separator characters (Unicode categories `Cc`, `Cf`, `Zl`, `Zp`), no nested `## ` headings, and UTF-8 byte length `<= 260` bytes.
  - Hand-edited leading `# ...` title lines are tolerated on read (and counted against file bytes/lines), while canonical CLI writes emit clean `## <id>` blocks only.

- **Rigid Memory Budget:**
  - `MAX_RULES = 10`
  - `MAX_BYTES = 2048` (UTF-8 encoded file size, ~500 tokens)
  - `MAX_LINES = 40`
  - `NEAR_BUDGET` threshold: `utilization_pct >= 80.0`, where `utilization_pct = round(max(rules/10, bytes/2048, lines/40) * 100, 1)`.
  - Overflow policy: `COMPRESS_OR_DELETE_BEFORE_ADD`.

- **Write semantics (fail-closed):**
  - Acquires `flock` on `~/.squirrel/.global-rules.lock`.
  - Refuses symlinked `~/.squirrel/` or symlink/hardlink (`st_nlink != 1`)/non-regular `~/.squirrel/global-rules.md`.
  - Writes via `atomic_replace` (`0600`, `fsync` file + parent directory).
  - Refuses any write that exceeds the budget or fails deterministic lint.
  - `~/.squirrel/global-rules.md` is **never** added to `scripts/allow-checkpoint.sh` (explicit user confirmation preserved; no silent auto-approval).

- **Hook read semantics (fail-open, whole-block only):**
  - Hooks parse complete `## <id>` blocks and keep only whole blocks that fit within `10` rules, `2048` bytes, and `40` lines — **never** truncating a rule mid-line or mid-negation by byte offset.
  - A block whose body contains a control character (tab excepted), U+2028, or U+2029 is skipped as malformed: it could render as a line break and forge an injected line.
  - The file is not read when `~/.squirrel` itself is a symlink.
  - If any block is skipped due to overflow, or if the file is unsafe (symlink, hardlink, non-regular, unreadable) or malformed, the hook skips unsafe/overflowing content and emits an explicit warning line.

---

## 3. Agent-Native CLI Contract (`squirrel.py global-rules`)

No new human-facing skill is added under `skills/` (keeping the existing 10 entries intact). All rule management is exposed via a compact subcommand group in `targets/codex/runtime/squirrel.py`:

```text
python3 <squirrel.py> global-rules <list|show|add|edit|remove|lint>
```

### Global CLI Rules

- **Output:** 100% structured JSON on `stdout` (no ANSI codes, no ASCII tables, no interactive prompts). Compact `--help`.
- **Dry-run by default:** `add`, `edit`, and `remove` perform dry-runs unless `--yes` is passed.
- **CAS concurrency control:** Every mutating call (`--yes`) requires `--expected <sha256>` (or `--expected missing` when the file does not exist yet). A mismatch fails closed with `error_code: "REVISION_CONFLICT"` and returns current `revision` and `budget`.
- **Standard fields:** Every success response includes `ok: true`, `path`, `revision` (`sha256` or `"missing"`), `budget` (with `utilization_pct`, `policy`, `near_budget`, `warnings`), and `warnings[]`. Mutations also return `dry_run`, `changed`, `previous_revision`, and compact `diff`. `revision` is always the revision on disk, so it is safe to pass to `--expected`; a dry-run reports the would-be revision separately as `next_revision`.
- **Actionable errors:** Errors emit structured JSON on `stdout` (`ok: false`, `error_code`, `message`, `suggested_fix`, plus `budget`, `revision`, and `candidates_to_prune` on `BUDGET_EXCEEDED`) and exit with status `2`. This includes usage errors (`INVALID_ARGUMENTS`) and text that is not valid UTF-8 (`INVALID_ENCODING`).

### Subcommands

| Subcommand | Flags | Behavior |
| --- | --- | --- |
| `list` | — | Lists all rules (`id`, `body`, `lines`, `bytes`), `revision`, `budget`, `warnings`. |
| `show` | `--id <id>` | Shows one rule or fails with `RULE_NOT_FOUND`. |
| `add` | `--id <id>` (`--body <text>` or `--stdin`) `[--expected <sha256>]` `[--yes]` | Lints candidate, enforces budget (`COMPRESS_OR_DELETE_BEFORE_ADD`), previews or writes. |
| `edit` | `--id <id>` (`--body <text>` or `--stdin`) `[--expected <sha256>]` `[--yes]` | Replaces existing rule body after lint + budget check. |
| `remove` | `--id <id>` `[--expected <sha256>]` `[--yes]` | Removes existing rule; writes empty file (0 bytes) when last rule is removed. |
| `lint` | `[--id <id> (--body <text> \| --stdin)]` | Runs deterministic gate on `~/.squirrel/global-rules.md` or on a candidate rule. |

### Deterministic Lint Gate

**Blocking errors (`errors[]` — reject `add`/`edit` and return `ok: false` in `lint`):**
- `INVALID_RULE_ID`: ID fails `^[a-z0-9][a-z0-9_-]{0,47}$`.
- `DUPLICATE_RULE_ID`: ID already exists.
- `EMPTY_RULE_BODY`: Body is empty after trimming.
- `RULE_TOO_MANY_LINES`: Body exceeds 2 lines, or contains blank lines, `\r`, or NUL.
- `MALFORMED_RULE_BODY`: Body contains a `Cc`, `Cf`, `Zl`, or `Zp` character, or a `##` heading.
- `RULE_TOO_LARGE`: Body exceeds 260 UTF-8 bytes.
- `SECRET_DETECTED`: Credential/token patterns (`api_key`, `password`, `secret`, `token`, `ghp_`, `gho_`, `github_pat_`, `sk-`, `AKIA...`, `Bearer ...`, `xox...`, PEM private keys, `scheme://user:password@host`). Names may carry a prefix (`DB_PASSWORD`). After a colon the value must look like a credential (quoted, containing a digit, or the last word on its line), so prose such as `Never log a password: redact it first` is accepted.
- `RESERVED_PREFIX_SPOOFING`: Any body line (after stripping non-printable-ASCII leading bytes `<=0x20` / `>=0x7F` and lowercasing, matching `load-profile.sh`) starts with any reserved squirrel-mode prefix.
- `BUDGET_EXCEEDED`: Resulting file exceeds 10 rules, 2048 bytes, or 40 lines.
- `MALFORMED_FILE` / `UNSAFE_PATH`: Structural syntax error or unsafe path (symlink/hardlink/non-regular).

**Non-blocking warnings (`warnings[]`):**
- `PROJECT_LEAK_PATH`: Absolute filesystem paths (Unix `/Users/...`, `/home/...`, `/tmp/...`, `/var/...`, `/opt/...`, `/etc/...`, or Windows drive paths `C:\...`).
- `PROJECT_LEAK_TICKET`: Tracker/PR/issue keys (`[A-Z]{2,10}-[0-9]+`, `PR #[0-9]+`, `issue #[0-9]+`).
- `PROJECT_LEAK_URL`: Embedded `http://` or `https://` URLs.
- `PROJECT_LEAK_DATE`: Fixed dates (`YYYY-MM-DD` or `DD/MM/YYYY`).
- `HIGH_LEXICAL_OVERLAP`: Token Jaccard similarity `> 0.65` against another existing rule (lowercase alphanumeric words length `>= 3`), suggesting merging via `edit`.
- `NEAR_BUDGET`: `utilization_pct >= 80.0`.

---

## 4. Injection, Discovery & Compatibility Across 5 Targets

### 1. Claude Code (`scripts/load-profile.sh`)
- **SessionStart only** (zero cost on `UserPromptSubmit`).
- Loads `~/.squirrel/global-rules.md` fail-open by whole `## <id>` blocks, refusing symlink/hardlink/non-regular files with an explicit warning.
- Passes the loaded body through `neutralise_forged_lines` (and registers all new prefixes in `SQUIRREL_RESERVED_LINE_PREFIXES`):
  - `Global behavior rules (`
  - `Global rules precedence:`
  - `Global rules CLI:`
  - `[squirrel-mode: global-rules.md`
  - `End global behavior rules.`
- Emits the global-rules block **above** `Session off-token:` (preserving the `skills/dig/SKILL.md` position invariant) and emits `Global rules CLI: python3 <path>/targets/codex/runtime/squirrel.py global-rules --help` **below** `Session off-token:` whenever `squirrel.py` is present at `<plugin_root>/targets/codex/runtime/squirrel.py`.

### 2. Antigravity CLI (`squirrel.py session-hook --format antigravity` & `targets/antigravity/GEMINI.md`)
- `session-hook --format antigravity` injects the framed global-rules block (fail-open whole-block reader + anti-spoofing + explicit 4-layer precedence) and `Global rules CLI:` line at startup.
- `targets/antigravity/GEMINI.md` notes startup loading of `~/.squirrel/global-rules.md` and manual read fallback if not injected.

### 3. Codex (`squirrel.py session-hook --format codex` & `targets/codex/AGENTS.md`)
- With optional session hook enabled: `session-hook --format codex` injects the exact same framed global-rules block + explicit precedence + `Global rules CLI:` line.
- Without hook: `targets/codex/AGENTS.md` (generated by `scripts/build.sh`) carries a concise best-effort note pointing to `~/.squirrel/global-rules.md`, precedence, and the CLI.

### 4. OpenCode (`opencode v2.5.1` — `squirrel.py opencode-enable` / `opencode-disable`)
- Empirically verified on local `opencode v2.5.1`:
  - `opencode debug config --standalone` accepts an external absolute path (`<HOME>/.squirrel/global-rules.md`) inside `"instructions"` in `~/.config/opencode/opencode.json` (`RC=0`) and respects `XDG_CONFIG_HOME`.
  - `opencode debug config --standalone` also loads `opencode.jsonc` when present.
  - Note: live runtime prompt ordering / `external_directory` permission behavior inside an interactive model turn was not executed offline; the micro-block in `AGENTS.md` mitigates recency bias and `opencode-enable` never alters `permissions` automatically.
- Subcommands (`--dry-run` default, `--yes` to write, 100% JSON output):
  - `opencode-enable [--yes] [--config-dir PATH] [--runtime-path PATH]`
  - `opencode-disable [--yes] [--config-dir PATH] [--runtime-path PATH]`
- Behavior:
  - Fails closed with `UNSUPPORTED_JSONC` if `opencode.jsonc` exists in the config directory.
  - Refuses symlinks/hardlinks/non-regular files on config directories, `opencode.json`, `AGENTS.md`, and `~/.squirrel/global-rules.md`.
  - Registers the resolved absolute path of `~/.squirrel/global-rules.md` in `opencode.json` `instructions[]`, preserving all existing keys and entries and never touching `permissions`.
  - Writes only a delimited 5-line micro-block (`<!-- BEGIN SQUIRREL-GLOBAL-RULES -->` ... `<!-- END SQUIRREL-GLOBAL-RULES -->`) in `~/.config/opencode/AGENTS.md` stating precedence + CLI command (single source of truth; never duplicates rules into `AGENTS.md`; preserves all surrounding user text byte-for-byte with fence-aware marker scanning).
  - `opencode-disable` after `opencode-enable` restores `AGENTS.md` byte-for-byte, including an existing empty file, and deletes `AGENTS.md` or `opencode.json` only when `opencode-enable` created it. An existing `opencode.json` keeps its keys and entries but is re-indented. Existing file permissions are kept.
  - `targets/codex/install.sh --uninstall --yes` and `targets/antigravity/install.sh --uninstall --yes` run `opencode-disable` first when the `AGENTS.md` block names a runtime under `~/.agents/skills/`. If it fails, the installed runtime is kept. A custom `--config-dir` is not discovered.
  - Fails closed with `UNCLOSED_FENCE` when `AGENTS.md` has a code fence that is never closed.

### 5. Cursor (`targets/cursor/squirrel-mode.mdc`)
- Honest 1-line fallback generated by `scripts/build.sh` stating that Cursor has no automatic loader for `~/.squirrel/global-rules.md`, naming the precedence order, and pointing to the file for manual reading or editing. It names no executable: the rule is installed globally, so a repository-relative path could resolve to a file supplied by another project.

---

## 5. Evaluation Design (`evals/global-rules/`)

Offline-verifiable eval harness mirroring `evals/profile-obedience/`:
- `DESIGN.md`: binary `PASS` / `FAIL` rubrics + `NOT-MEASURABLE` gate when the target rule is absent from `--rules`, plus arm B (control, no `global-rules.md`) vs arm C (treatment, with `rules-fixture.md`).
- Three mandatory factual prompt probes:
  1. Factual question with an authoritative local source file available.
  2. Factual question with no authoritative source available.
  3. Mixed question requiring explicit separation of verified fact from hypothesis/inference.
- `grade.py`: deterministic mechanical grader (`PASS`, `FAIL`, `NOT-MEASURABLE`, `INDETERMINATE`).
- `mutation-check.py`: offline regression suite proving the grader detects both **false positives** and **false negatives** across all three probes plus `NOT-MEASURABLE`.
- `run.sh`: POSIX `sh` runner with control arm B and treatment arm C, never writing to `~/.squirrel/global-rules.md`.
