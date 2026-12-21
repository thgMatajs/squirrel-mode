#!/bin/sh
set -eu
unset CDPATH
script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
. "$script_dir/lib/assert.sh"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/squirrel-codex-compat.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
home="$tmp/home"
mkdir -p "$home/.codex"
export HOME="$home"
runtime="$repo_root/targets/codex/runtime/squirrel.py"

sh "$repo_root/targets/codex/install.sh" --yes >"$tmp/install.out"
for skill in squirrel-checkpoint squirrel-pickup squirrel-stash squirrel-dig; do
  assert_file_exists "$home/.agents/skills/$skill/SKILL.md" "installer installs $skill"
  assert_contains "$(cat "$home/.agents/skills/$skill/SKILL.md")" "name: $skill" "installed skill declares matching name"
  assert_eq "$(cat "$runtime")" "$(cat "$home/.agents/skills/$skill/squirrel.py")" "installed runtime matches canonical source"
  assert_file_exists "$home/.agents/skills/$skill/squirrel.py" "installer bundles runtime in $skill"
  assert_contains "$(cat "$home/.agents/skills/$skill/squirrel.py")" "GENERATED FILE" "runtime has ownership banner"
done
assert_file_exists "$home/.agents/skills/digest/SKILL.md" "existing digest skill remains installed"
assert_contains "$(cat "$home/.codex/AGENTS.md")" "These rules shape what the user reads. They do not limit the completeness of text addressed to other agents or tools" "installed Codex rules include response-scope paragraph"

git init -q "$tmp/repo"
git -C "$tmp/repo" config user.email tests@example.invalid
git -C "$tmp/repo" config user.name "Squirrel Tests"
mkdir -p "$tmp/repo/subdir"
printf 'seed\n' >"$tmp/repo/file"
git -C "$tmp/repo" add file
git -C "$tmp/repo" commit -qm seed
git -C "$tmp/repo" branch worktree-test
git -C "$tmp/repo" worktree add -q "$tmp/worktree" worktree-test
root_id=$(python3 "$runtime" identity --cwd "$tmp/repo")
sub_id=$(python3 "$runtime" identity --cwd "$tmp/repo/subdir")
tree_id=$(python3 "$runtime" identity --cwd "$tmp/worktree")
assert_eq "$root_id" "$sub_id" "root and subdirectory share checkpoint identity"
assert_eq "$root_id" "$tree_id" "linked worktree shares checkpoint identity"

show=$(python3 "$runtime" checkpoint-show --cwd "$tmp/repo")
revision=$(printf '%s' "$show" | python3 -c 'import json,sys; print(json.load(sys.stdin)["revision"])')
assert_eq missing "$revision" "missing checkpoint is explicit"
printf '%s\n' '## Doing' '' 'A test task.' '' '## Next' '' 'Run the suite.' | python3 "$runtime" checkpoint-write --cwd "$tmp/repo/subdir" --expected missing >"$tmp/write.out"
assert_contains "$(python3 "$runtime" checkpoint-show --cwd "$tmp/worktree")" '"body": "## Doing' "new session reads shared checkpoint"

if printf 'bad\n' | python3 "$runtime" checkpoint-write --cwd "$tmp/repo" --expected missing >"$tmp/cas.out" 2>&1; then
  cas=unexpected-success
else
  cas=$(cat "$tmp/cas.out")
fi
assert_contains "$cas" "changed since it was read" "stale checkpoint revision refuses lost update"
show=$(python3 "$runtime" checkpoint-show --cwd "$tmp/repo")
revision=$(printf '%s' "$show" | python3 -c 'import json,sys; print(json.load(sys.stdin)["revision"])')
path=$(printf '%s' "$show" | python3 -c 'import json,sys; print(json.load(sys.stdin)["path"])')
touch -t 202001010000 "$path"
assert_contains "$(python3 "$runtime" checkpoint-show --cwd "$tmp/repo")" '"stale": true' "old checkpoint is marked stale"

printf '## Doing\nSession A\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session session-a --expected missing >"$tmp/session-a"
printf '## Doing\nSession B\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/worktree" --session session-b --expected missing >"$tmp/session-b"
assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/repo/subdir" --session session-a)" 'Session A' "session A is shared across worktrees"
assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/repo" --session session-b)" 'Session B' "session B does not overwrite session A"
assert_contains "$(python3 "$runtime" session-list --cwd "$tmp/worktree")" 'session-a' "session discovery finds prior session"
session_revision=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["revision"])' "$tmp/session-a")
printf '## Doing\nSession A\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session session-a --expected "$session_revision" >"$tmp/session-unchanged"
assert_contains "$(cat "$tmp/session-unchanged")" '"changed": false' "unchanged checkpoint is not rewritten"
if printf '## Doing\nConflict\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session session-a --expected missing >"$tmp/session-conflict" 2>&1; then
  cas=unexpected-success
else
  cas=$(cat "$tmp/session-conflict")
fi
assert_contains "$cas" "changed since it was read" "session checkpoint rejects stale revision"
if python3 "$runtime" session-show --cwd "$tmp/repo" --session '../outside' >"$tmp/session-invalid" 2>&1; then
  invalid=unexpected-success
else
  invalid=$(cat "$tmp/session-invalid")
fi
assert_contains "$invalid" "invalid session identifier" "session identity cannot escape checkpoint directory"
if printf 'malformed\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session bad --expected missing >"$tmp/session-invalid" 2>&1; then
  invalid=unexpected-success
else
  invalid=$(cat "$tmp/session-invalid")
fi
assert_contains "$invalid" "malformed session checkpoint" "malformed checkpoint is rejected"
if printf '## Doing\nPaid R$ 123,45\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session private --expected missing >"$tmp/session-private" 2>&1; then
  private=unexpected-success
else
  private=$(cat "$tmp/session-private")
fi
assert_contains "$private" "possible credential or financial amount" "session checkpoint rejects obvious financial amounts"
session_path=$(python3 "$runtime" session-show --cwd "$tmp/repo" --session session-b | python3 -c 'import json,sys; print(json.load(sys.stdin)["path"])')
touch -t 202001010000 "$session_path"
assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/worktree" --session session-b)" '"stale": true' "old session checkpoint is marked stale"
session_dir=$(dirname "$session_path")
printf 'broken\n' >"$session_dir/malformed.md"
assert_contains "$(python3 "$runtime" session-list --cwd "$tmp/repo")" '"error": "unreadable or unsafe checkpoint"' "discovery reports malformed checkpoint"
ln -s "$session_path" "$session_dir/unsafe.md"
assert_contains "$(python3 "$runtime" session-list --cwd "$tmp/repo")" '"error": "unreadable or unsafe checkpoint"' "discovery refuses symlink checkpoints"
race=$(python3 - "$runtime" "$tmp/repo" <<'PY'
import subprocess, sys
runtime, cwd = sys.argv[1:]
cmd = [sys.executable, runtime, 'session-write', '--cwd', cwd, '--session', 'race', '--expected', 'missing']
procs = [subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE) for _ in range(2)]
for p in procs:
    p.stdin.write(b'## Doing\nRace\n## Next\nContinue\n')
    p.stdin.close()
for p in procs:
    p.wait()
print(sorted(p.returncode for p in procs))
PY
)
assert_eq '[0, 2]' "$race" "concurrent writes detect competing revision"

printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"true"}]}]}}' >"$home/.codex/hooks.json"
python3 "$runtime" hooks-enable >"$tmp/hooks-enabled"
assert_contains "$(cat "$home/.codex/hooks.json")" 'session-hook' "opt-in installs session hook"
assert_contains "$(cat "$home/.codex/hooks.json")" '"Stop"' "opt-in preserves other hooks"
printf '{"hook_event_name":"SessionStart","session_id":"session-a","cwd":"%s","source":"resume"}' "$tmp/repo" | python3 "$runtime" session-hook >"$tmp/hook-context"
assert_contains "$(cat "$tmp/hook-context")" 'session-show' "hook injects checkpoint instructions"
assert_contains "$(cat "$tmp/hook-context")" 'session-a' "hook injects session identity"
printf '{"hook_event_name":"SessionStart","session_id":"session-a","cwd":"%s","source":"compact"}' "$tmp/repo" | python3 "$runtime" session-hook >"$tmp/hook-compact"
assert_contains "$(cat "$tmp/hook-compact")" 'source: compact' "compaction restores session instructions"
assert_contains "$(cat "$tmp/hook-compact")" 'session-a' "compaction retains session identity"
printf '[]' | python3 "$runtime" session-hook >"$tmp/hook-error"
assert_contains "$(cat "$tmp/hook-error")" '"systemMessage"' "invalid hook input warns without blocking"
python3 "$runtime" hooks-disable >"$tmp/hooks-disabled"
assert_contains "$(cat "$home/.codex/hooks.json")" '"Stop"' "opt-out preserves other hooks"
if grep -q 'session-hook' "$home/.codex/hooks.json"; then disabled=no; else disabled=yes; fi
assert_eq yes "$disabled" "opt-out removes own hook"
python3 "$runtime" hooks-enable >"$tmp/hooks-enabled-again"
python3 - "$home/.codex/hooks.json" <<'PY'
import json,sys
path = sys.argv[1]
with open(path) as f: config = json.load(f)
config['hooks']['SessionStart'][0]['hooks'][0]['timeout'] = 8
with open(path, 'w') as f: json.dump(config, f)
PY
if python3 "$runtime" hooks-disable >"$tmp/hooks-modified" 2>&1; then modified=unexpected-success; else modified=$(cat "$tmp/hooks-modified"); fi
assert_contains "$modified" "hook was modified" "opt-out refuses to erase a modified hook"
printf '%s\n' '{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"true"}]}]}}' >"$home/.codex/hooks.json"

canonical_repo=$(cd "$tmp/repo" && pwd -P)
legacy_slug=$(printf '%s' "$canonical_repo" | cksum | awk -v base="$(basename "$canonical_repo")" '{print base "-" $1}')
mkdir -p "$home/.squirrel/hoard/global" "$home/.squirrel/hoard/projects/$legacy_slug"
cat >"$home/.squirrel/hoard/global/20261130T000000Z-global-test.md" <<'EOF'
---
type: feedback
importance: 4
tags: tests
created: 20261130T000000Z
last_used: 20261130T000000Z
uses: 0
status: active
superseded_by:
title: global test memory
---
Global preference.
EOF
cat >"$home/.squirrel/hoard/projects/$legacy_slug/20261130T000000Z-project-test.md" <<'EOF'
---
type: decision
importance: 4
tags: tests
created: 20261130T000000Z
status: active
superseded_by:
title: project test memory
---
Current repository convention.
status: active
superseded_by: body literal
uses: 777
last_used: body literal
EOF
results=$(python3 "$runtime" search --scope both --cwd "$tmp/repo/subdir" --query test --limit 5)
assert_contains "$results" "global test memory" "search includes existing global Claude memory"
assert_contains "$results" "project test memory" "search includes legacy project memory from repository root"
global_only=$(python3 "$runtime" search --scope global --cwd "$tmp/repo" --query test --limit 5)
assert_contains "$global_only" "global test memory" "global scope searches global layer"
assert_not_contains "$global_only" "project test memory" "global scope excludes project layer"
project_only=$(python3 "$runtime" search --scope project --cwd "$tmp/repo" --query test --limit 5)
assert_contains "$project_only" "project test memory" "project scope searches current project"
assert_not_contains "$project_only" "global test memory" "project scope excludes global layer"
git init -q "$tmp/other-repo"
git -C "$tmp/other-repo" config user.email tests@example.invalid
git -C "$tmp/other-repo" config user.name "Squirrel Tests"
printf 'other\n' >"$tmp/other-repo/file"
git -C "$tmp/other-repo" add file
git -C "$tmp/other-repo" commit -qm other
other=$(python3 "$runtime" search --scope both --cwd "$tmp/other-repo" --query convention --limit 5)
assert_not_contains "$other" "project test memory" "project scope does not leak outside current identity"
read_result=$(python3 "$runtime" memory-read --scope project --cwd "$tmp/repo/subdir" --id 20261130T000000Z-project-test)
assert_contains "$read_result" "Current repository convention" "selected legacy Claude memory is readable"
assert_contains "$(cat "$home/.squirrel/hoard/projects/$legacy_slug/20261130T000000Z-project-test.md")" "uses: 777" "memory reads are read-only when usage fields are absent from frontmatter"

# Unsafe supersession IDs are rejected before constructing a target path or writing a new record.
printf 'outside sentinel\n' >"$tmp/outside.md"
if printf 'replacement body\n' | python3 "$runtime" memory-write --scope global --title 'path traversal attempt' --type decision --source test --source-date 2026-11-30 --supersedes '../../outside' >"$tmp/traversal.out" 2>&1; then
  traversal=unexpected-success
else
  traversal=$(cat "$tmp/traversal.out")
fi
assert_contains "$traversal" "invalid superseded memory id" "supersedes rejects traversal ids"
assert_eq "outside sentinel" "$(cat "$tmp/outside.md" | tr -d '\n')" "traversal target remains unchanged"

# New memories stay compatible with the existing Claude shell parser, including supersession status.
old_id=20261130T000000Z-project-test
printf 'A replacement fact.\n' | python3 "$runtime" memory-write --scope project --cwd "$tmp/repo" --title 'interop replacement' --type decision --importance 4 --tags 'interop safe' --source 'user correction' --source-date 2026-11-30 --supersedes "$old_id" >"$tmp/supersede.out"
new_id=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["id"])' "$tmp/supersede.out")
assert_contains "$(cat "$home/.squirrel/hoard/projects/$legacy_slug/$old_id.md")" "status: superseded" "supersession marks original inactive"
assert_contains "$(cat "$home/.squirrel/hoard/projects/$legacy_slug/$old_id.md")" "superseded_by: $new_id" "supersession records plain compatible id"
assert_contains "$(cat "$home/.squirrel/hoard/projects/$legacy_slug/$old_id.md")" "superseded_by: body literal" "frontmatter edit preserves metadata-looking body text"
assert_contains "$(cat "$home/.squirrel/hoard/projects/$legacy_slug/$old_id.md")" "uses: 777" "frontmatter edit preserves body values when usage fields are missing"
interop=$(HOME="$home" sh "$repo_root/scripts/hoard-search.sh" --slug "$legacy_slug" interop)
assert_contains "$interop" "interop replacement" "Claude hoard search reads Codex-created metadata"
assert_not_contains "$interop" "project test memory" "Claude hoard search excludes superseded record by default"

# Supersession journal recovers an interruption after the old entry is deactivated.
cat >"$home/.squirrel/hoard/projects/$legacy_slug/20261130T000002Z-crash-source.md" <<'EOF'
---
type: decision
importance: 3
tags: recovery
created: 20261130T000002Z
last_used: 20261130T000002Z
uses: 0
status: active
superseded_by:
title: crash source
source: test
source_date: 2026-11-30
---
Source for interrupted replacement.
EOF
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$repo_root/targets/codex/runtime" HOME="$home" python3 - "$runtime" "$legacy_slug" "20261130T000002Z-crash-source" "$tmp/repo" <<'PYFAIL'
import importlib.util, io, pathlib, sys, types
runtime, slug, old_id, repo = sys.argv[1:]
spec = importlib.util.spec_from_file_location("squirrel_runtime", runtime)
mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
original_create = mod.atomic_create
def fail_once(path, data):
    if path.name.endswith("-crash-recovery.md"):
        raise OSError("injected interruption")
    return original_create(path, data)
mod.atomic_create = fail_once
args = types.SimpleNamespace(scope="project", cwd=repo,
    title="crash recovery", type="decision", importance=3, tags="recovery",
    source="test", source_date="2026-11-30", supersedes=old_id)
mod.sys.stdin = io.StringIO("replacement is durable\n")
try:
    mod.memory_write(args)
except OSError as exc:
    assert "injected interruption" in str(exc)
else:
    raise AssertionError("failure injection did not interrupt supersession")
finally:
    mod.atomic_create = original_create
PYFAIL
# The injected helper used a temporary location argument, so recover by searching the actual project layer.
recovered=$(python3 "$runtime" search --scope project --cwd "$tmp/repo" --query recovery --limit 5)
assert_contains "$recovered" "crash recovery" "next helper search recovers interrupted supersession journal"
assert_contains "$(cat "$home/.squirrel/hoard/projects/$legacy_slug/$old_id.md")" "status: superseded" "recovery leaves old version inactive"

# Same-target concurrent supersessions serialize; only one replacement is created.
cat >"$home/.squirrel/hoard/global/20261130T000001Z-race-source.md" <<'EOF'
---
type: decision
importance: 3
tags: race
created: 20261130T000001Z
last_used: 20261130T000001Z
uses: 0
status: active
superseded_by:
title: race source
source: test
source_date: 2026-11-30
---
Race source.
EOF
(printf 'first race outcome\n' | python3 "$runtime" memory-write --scope global --title 'race first' --type decision --source test --source-date 2026-11-30 --supersedes 20261130T000001Z-race-source >"$tmp/race1.out" 2>&1; echo $? >"$tmp/race1.status") &
pid1=$!
(printf 'second race outcome\n' | python3 "$runtime" memory-write --scope global --title 'race second' --type decision --source test --source-date 2026-11-30 --supersedes 20261130T000001Z-race-source >"$tmp/race2.out" 2>&1; echo $? >"$tmp/race2.status") &
pid2=$!
wait "$pid1" || true
wait "$pid2" || true
race_results=$(python3 "$runtime" search --scope global --query race --limit 10)
race_active=$(printf '%s' "$race_results" | python3 -c 'import json,sys; print(sum(1 for r in json.load(sys.stdin)["results"] if r["title"].startswith("race first") or r["title"].startswith("race second")))')
assert_eq 1 "$race_active" "same-target concurrent supersessions produce one active replacement"

# Parent symlink guards reject read, search, and write before following external data.
check_symlink_layer() {
  label=$1
  scope=$2
  for action in write search read; do
    case "$action" in
      write)
        if printf 'body\n' | python3 "$runtime" memory-write --scope "$scope" --cwd "$tmp/repo" --title "blocked-$label" --type reference --source test --source-date 2026-11-30 >"$tmp/unsafe-op.out" 2>&1; then unsafe_result=unexpected-success; else unsafe_result=$(cat "$tmp/unsafe-op.out"); fi
        ;;
      search)
        if python3 "$runtime" search --scope "$scope" --cwd "$tmp/repo" --query guard >"$tmp/unsafe-op.out" 2>&1; then unsafe_result=unexpected-success; else unsafe_result=$(cat "$tmp/unsafe-op.out"); fi
        ;;
      read)
        if python3 "$runtime" memory-read --scope "$scope" --cwd "$tmp/repo" --id safe-id >"$tmp/unsafe-op.out" 2>&1; then unsafe_result=unexpected-success; else unsafe_result=$(cat "$tmp/unsafe-op.out"); fi
        ;;
    esac
    assert_contains "$unsafe_result" "refusing symlink directory" "$label symlink blocks $action"
  done
}

unsafe_home="$tmp/unsafe-global-home"
external="$tmp/external-squirrel"
mkdir -p "$unsafe_home" "$external"
ln -s "$external" "$unsafe_home/.squirrel"
export HOME="$unsafe_home"
check_symlink_layer "squirrel root" global

unsafe_home="$tmp/unsafe-projects-home"
mkdir -p "$unsafe_home/.squirrel/hoard" "$tmp/external-projects"
ln -s "$tmp/external-projects" "$unsafe_home/.squirrel/hoard/projects"
export HOME="$unsafe_home"
check_symlink_layer "projects parent" project

unsafe_home="$tmp/unsafe-project-layer-home"
project_slug=$(python3 - "$tmp/repo" <<'PYSLUG'
import os, pathlib, subprocess, re, sys
env = {k: v for k, v in os.environ.items() if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR")}
env["LC_ALL"] = "C"
root = pathlib.Path(sys.argv[1]).resolve()
raw = subprocess.run(['git', '-C', str(root), 'rev-parse', '--git-common-dir'], check=True, text=True, stdout=subprocess.PIPE, env=env).stdout.strip()
common = pathlib.Path(raw); common = common if common.is_absolute() else root / common
resolved = common.resolve().parent if common.resolve().name == '.git' else common.resolve()
safe = re.sub(rb'[^A-Za-z0-9._-]', b'-', os.fsencode(resolved.name)).decode('ascii') or 'root'
print(safe + '-' + subprocess.run(['cksum'], input=os.fsencode(str(resolved)), check=True, stdout=subprocess.PIPE).stdout.decode().split()[0])
PYSLUG
)
mkdir -p "$unsafe_home/.squirrel/hoard/projects" "$tmp/external-project-layer"
ln -s "$tmp/external-project-layer" "$unsafe_home/.squirrel/hoard/projects/$project_slug"
export HOME="$unsafe_home"
check_symlink_layer "project layer" project

unsafe_home="$tmp/unsafe-global-layer-home"
mkdir -p "$unsafe_home/.squirrel/hoard" "$tmp/external-global-layer"
ln -s "$tmp/external-global-layer" "$unsafe_home/.squirrel/hoard/global"
export HOME="$unsafe_home"
check_symlink_layer "global layer" global
export HOME="$home"

# Newline metadata cannot create extra frontmatter keys.
if printf 'body\n' | python3 "$runtime" memory-write --scope global --title 'valid newline title' --type reference --tags 'ok\nstatus: active' --source test --source-date 2026-11-30 >"$tmp/injection.out" 2>&1; then
  injection=unexpected-success
else
  injection=$(cat "$tmp/injection.out")
fi
assert_contains "$injection" "unsafe for shared plain frontmatter" "metadata frontmatter injection is rejected"

# Pair integrity: a foreign member preserves the entire Codex state-skill/helper pair.
pairhome="$tmp/pair-home"
mkdir -p "$pairhome/.codex" "$pairhome/.agents/skills/squirrel-stash"
export HOME="$pairhome"
printf 'foreign runtime\n' >"$pairhome/.agents/skills/squirrel-stash/squirrel.py"
sh "$repo_root/targets/codex/install.sh" --yes >"$tmp/pair-install.out"
assert_file_absent "$pairhome/.agents/skills/squirrel-stash/SKILL.md" "foreign runtime prevents pairing an absent skill"
assert_eq 'foreign runtime' "$(cat "$pairhome/.agents/skills/squirrel-stash/squirrel.py")" "foreign runtime preserved"
sh "$repo_root/targets/codex/install.sh" --uninstall --yes >"$tmp/pair-uninstall.out"
assert_eq 'foreign runtime' "$(cat "$pairhome/.agents/skills/squirrel-stash/squirrel.py")" "uninstall preserves foreign runtime pair"

pairhome2="$tmp/pair-home2"
mkdir -p "$pairhome2/.codex" "$pairhome2/.agents/skills/squirrel-dig"
export HOME="$pairhome2"
printf 'foreign skill\n' >"$pairhome2/.agents/skills/squirrel-dig/SKILL.md"
sh "$repo_root/targets/codex/install.sh" --yes >"$tmp/pair2-install.out"
assert_file_absent "$pairhome2/.agents/skills/squirrel-dig/squirrel.py" "foreign skill prevents installing a helper"
assert_eq 'foreign skill' "$(cat "$pairhome2/.agents/skills/squirrel-dig/SKILL.md")" "foreign skill preserved"
sh "$repo_root/targets/codex/install.sh" --uninstall --yes >"$tmp/pair2-uninstall.out"
assert_eq 'foreign skill' "$(cat "$pairhome2/.agents/skills/squirrel-dig/SKILL.md")" "uninstall preserves foreign skill pair"

pairhome3="$tmp/pair-home3"
mkdir -p "$pairhome3/.codex"
export HOME="$pairhome3"
sh "$repo_root/targets/codex/install.sh" --yes >"$tmp/pair3-first.out"
cp "$pairhome3/.agents/skills/squirrel-pickup/SKILL.md" "$tmp/owned-pickup.md"
printf 'foreign helper\n' >"$pairhome3/.agents/skills/squirrel-pickup/squirrel.py"
sh "$repo_root/targets/codex/install.sh" --yes >"$tmp/pair3-upgrade.out"
assert_eq "$(cat "$tmp/owned-pickup.md")" "$(cat "$pairhome3/.agents/skills/squirrel-pickup/SKILL.md")" "upgrade preserves owned half beside foreign helper"
assert_eq 'foreign helper' "$(cat "$pairhome3/.agents/skills/squirrel-pickup/squirrel.py")" "upgrade preserves foreign helper"
sh "$repo_root/targets/codex/install.sh" --uninstall --yes >"$tmp/pair3-uninstall.out"
assert_file_exists "$pairhome3/.agents/skills/squirrel-pickup/SKILL.md" "uninstall preserves paired files when one member is foreign"
assert_eq 'foreign helper' "$(cat "$pairhome3/.agents/skills/squirrel-pickup/squirrel.py")" "uninstall preserves foreign helper"
export HOME="$home"

mkdir -p "$home/.agents/skills/squirrel-dig"
printf 'foreign\n' >"$home/.agents/skills/squirrel-dig/foreign.txt"
python3 "$home/.agents/skills/squirrel-checkpoint/squirrel.py" hooks-enable >"$tmp/installed-hook.out"
sh "$repo_root/targets/codex/install.sh" --uninstall --yes >"$tmp/uninstall.out"
if grep -q 'session-hook' "$home/.codex/hooks.json"; then disabled=no; else disabled=yes; fi
assert_eq yes "$disabled" "uninstall removes owned hook"
assert_file_exists "$session_path" "uninstall preserves session checkpoint"
assert_file_exists "$home/.agents/skills/squirrel-dig/foreign.txt" "uninstall preserves foreign skill files"
assert_file_exists "$home/.squirrel/hoard/global/20261130T000000Z-global-test.md" "uninstall preserves hoard data"
[ ! -e "$home/.agents/skills/squirrel-checkpoint/SKILL.md" ] && no_skill=removed || no_skill=present
assert_eq removed "$no_skill" "uninstall removes owned Codex skills"
[ ! -e "$home/.agents/skills/squirrel-checkpoint/squirrel.py" ] && no_runtime=removed || no_runtime=present
assert_eq removed "$no_runtime" "uninstall removes owned runtime"

# --- Issue #18: CA-01 (profile checkpoint_max_age_days), CA-02 (session-archive), CA-03 (session-write skeleton) ---
hygiene_home="$tmp/hygiene-home"
mkdir -p "$hygiene_home/.squirrel"
export HOME="$hygiene_home"

# CA-03: malformed session-write emits actionable 5-line (4 non-empty lines) format skeleton
if printf -- '- **Doing:** bullet\n- **Next:** bullet\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session bad-skel --expected missing >"$tmp/skel.out" 2>&1; then
  skel_rc=0
else
  skel_rc=$?
fi
skel_err=$(cat "$tmp/skel.out")
assert_eq "2" "$skel_rc" "malformed session-write exits with code 2"
assert_contains "$skel_err" "malformed session checkpoint: Doing and Next headings are required. Expected format:" "malformed session-write includes guidance header"
assert_contains "$skel_err" "## Doing" "malformed session-write skeleton includes Doing heading"
assert_contains "$skel_err" "<current task>" "malformed session-write skeleton includes task placeholder"
assert_contains "$skel_err" "## Next" "malformed session-write skeleton includes Next heading"
assert_contains "$skel_err" "<single startable step>" "malformed session-write skeleton includes next-step placeholder"

# CA-01: profile checkpoint_max_age_days precedence (CLI > env > profile.md > 14) and fail-open on reads
printf 'language: pt-BR\ncheckpoint_max_age_days: 7\n' >"$hygiene_home/.squirrel/profile.md"
printf '## Doing\nTen days old\n\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session ten-day --expected missing >"$tmp/ten-day.out"
ten_day_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/ten-day.out")
printf '## Doing\nShared ten days\n\n## Next\nContinue\n' | python3 "$runtime" checkpoint-write --cwd "$tmp/repo" --expected missing >"$tmp/shared-ten.out"
shared_ten_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/shared-ten.out")
python3 - "$ten_day_path" "$shared_ten_path" <<'PYAGE'
import os, sys, time
ten_days_ago = time.time() - (10 * 86400)
for p in sys.argv[1:]:
    os.utime(p, (ten_days_ago, ten_days_ago))
PYAGE

assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/repo" --session ten-day)" '"stale": true' "session-show honors profile checkpoint_max_age_days: 7"
assert_contains "$(python3 "$runtime" session-list --cwd "$tmp/repo")" '"stale": true' "session-list honors profile checkpoint_max_age_days: 7"
assert_contains "$(python3 "$runtime" checkpoint-show --cwd "$tmp/repo")" '"stale": true' "checkpoint-show honors profile checkpoint_max_age_days: 7"
assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/repo" --session ten-day --max-age-days 30)" '"stale": false' "CLI --max-age-days overrides profile.md"
assert_contains "$(SQUIRREL_CHECKPOINT_MAX_AGE_DAYS=30 python3 "$runtime" session-show --cwd "$tmp/repo" --session ten-day)" '"stale": false' "env SQUIRREL_CHECKPOINT_MAX_AGE_DAYS overrides profile.md"
assert_contains "$(SQUIRREL_CHECKPOINT_MAX_AGE_DAYS=30 python3 "$runtime" session-show --cwd "$tmp/repo" --session ten-day --max-age-days 5)" '"stale": true' "CLI --max-age-days overrides env var"

if python3 "$runtime" session-show --cwd "$tmp/repo" --session ten-day --max-age-days 0 >"$tmp/cli-zero.out" 2>&1; then
  cli_zero_rc=0
else
  cli_zero_rc=$?
fi
assert_eq "2" "$cli_zero_rc" "CLI --max-age-days 0 fails fast with exit 2"

printf 'checkpoint_max_age_days: 0\n' >"$hygiene_home/.squirrel/profile.md"
assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/repo" --session ten-day)" '"stale": false' "invalid profile max_age_days (0) fails open to 14 on reads"
rm -f "$hygiene_home/.squirrel/profile.md"
ln -s "$tmp/repo/file" "$hygiene_home/.squirrel/profile.md"
assert_contains "$(python3 "$runtime" session-list --cwd "$tmp/repo")" '"stale": false' "symlinked profile.md fails open to 14 on reads"
rm -f "$hygiene_home/.squirrel/profile.md"

# J5 + boundary tests: >4300-digit env var fails open on reads; 13d vs 15d pins default 14; fenced/duplicate profile lines
huge_digits=$(python3 -c 'print("9" * 5000)')
assert_contains "$(SQUIRREL_CHECKPOINT_MAX_AGE_DAYS="$huge_digits" python3 "$runtime" session-list --cwd "$tmp/repo")" '"stale": false' "5000-digit SQUIRREL_CHECKPOINT_MAX_AGE_DAYS fails open on reads"
assert_contains "$(SQUIRREL_CHECKPOINT_MAX_AGE_DAYS=abc python3 "$runtime" session-show --cwd "$tmp/repo" --session ten-day)" '"stale": false' "non-numeric SQUIRREL_CHECKPOINT_MAX_AGE_DAYS fails open on reads"
printf '## Doing\nThirteen days\n\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session age-13 --expected missing >"$tmp/age-13.out"
printf '## Doing\nFifteen days\n\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session age-15 --expected missing >"$tmp/age-15.out"
age13_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/age-13.out")
age15_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/age-15.out")
python3 - "$age13_path" "$age15_path" <<'PYBOUND'
import os, sys, time
now = time.time()
os.utime(sys.argv[1], (now - 13 * 86400, now - 13 * 86400))
os.utime(sys.argv[2], (now - 15 * 86400, now - 15 * 86400))
PYBOUND
assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/repo" --session age-13)" '"stale": false' "13-day checkpoint is fresh under default 14"
assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/repo" --session age-15)" '"stale": true' "15-day checkpoint is stale under default 14"
cat >"$hygiene_home/.squirrel/profile.md" <<'EOF'
```md
checkpoint_max_age_days: 1
```
checkpoint_max_age_days: 20
EOF
assert_contains "$(python3 "$runtime" session-show --cwd "$tmp/repo" --session age-15)" '"stale": false' "profile parser ignores fenced checkpoint_max_age_days"
rm -f "$hygiene_home/.squirrel/profile.md"

# CA-02: safe non-destructive session-archive (dry-run read-only, --yes moves expired only, collision disambiguation, fail-closed on invalid max-age & symlinks)
arch_home="$tmp/archive-home"
mkdir -p "$arch_home"
export HOME="$arch_home"

# Dry-run on fresh repo with no checkpoints creates nothing under ~/.squirrel
dry_empty=$(python3 "$runtime" session-archive --cwd "$tmp/repo")
assert_contains "$dry_empty" '"dry_run": true' "session-archive defaults to dry-run"
assert_contains "$dry_empty" '"archived": []' "session-archive dry-run reports empty list on fresh repo"
assert_file_absent "$arch_home/.squirrel" "session-archive dry-run is read-only and creates nothing under HOME/.squirrel"

printf '## Doing\nExpired v1\n\n## Next\nArchive me\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session old-sess --expected missing >"$tmp/arch-old.out"
printf '## Doing\nFresh task\n\n## Next\nKeep me\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session fresh-sess --expected missing >"$tmp/arch-fresh.out"
arch_old_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/arch-old.out")
arch_fresh_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/arch-fresh.out")
arch_slug_dir=$(dirname "$arch_old_path")
python3 - "$arch_old_path" "$arch_fresh_path" <<'PYARCH'
import os, sys, time
old_ts = time.time() - (20 * 86400)
fresh_ts = time.time() - (1 * 86400)
os.utime(sys.argv[1], (old_ts, old_ts))
os.utime(sys.argv[2], (fresh_ts, fresh_ts))
PYARCH

dry_arch=$(python3 "$runtime" session-archive --cwd "$tmp/repo")
assert_contains "$dry_arch" '"session": "old-sess"' "dry-run plans archiving 20-day-old session"
assert_not_contains "$dry_arch" '"session": "fresh-sess"' "dry-run excludes 1-day-old session"
assert_file_exists "$arch_old_path" "dry-run does not move expired checkpoint"
assert_file_absent "$arch_slug_dir/archive" "dry-run does not create archive directory"

# Invalid env fails closed on session-archive without touching files
if SQUIRREL_CHECKPOINT_MAX_AGE_DAYS=0 python3 "$runtime" session-archive --cwd "$tmp/repo" --yes >"$tmp/arch-badenv.out" 2>&1; then
  badenv_rc=0
else
  badenv_rc=$?
fi
assert_eq "2" "$badenv_rc" "session-archive fails closed when SQUIRREL_CHECKPOINT_MAX_AGE_DAYS is 0"
assert_file_exists "$arch_old_path" "failed session-archive leaves files untouched"

# Symlinked archive directory refuses with zero writes
ln -s "$tmp" "$arch_slug_dir/archive"
if python3 "$runtime" session-archive --cwd "$tmp/repo" --yes >"$tmp/arch-symdir.out" 2>&1; then
  symdir_rc=0
else
  symdir_rc=$?
fi
assert_eq "2" "$symdir_rc" "session-archive refuses symlinked archive directory"
assert_file_exists "$arch_old_path" "refused symlinked archive dir moves nothing"
rm -f "$arch_slug_dir/archive"

# Symlinked checkpoint candidate refuses with zero writes (even with valid expired file beside it)
ln -s "$tmp/repo/file" "$arch_slug_dir/evil-link.md"
if python3 "$runtime" session-archive --cwd "$tmp/repo" --yes >"$tmp/arch-symfile.out" 2>&1; then
  symfile_rc=0
else
  symfile_rc=$?
fi
assert_eq "2" "$symfile_rc" "session-archive refuses symlinked checkpoint file"
assert_file_exists "$arch_old_path" "refused symlinked checkpoint moves nothing"
assert_file_absent "$arch_slug_dir/archive" "refused symlinked checkpoint creates no archive dir"
rm -f "$arch_slug_dir/evil-link.md"

# Real archive (--yes) moves only expired file, preserves fresh file and contents
real_arch=$(python3 "$runtime" session-archive --cwd "$tmp/repo" --yes)
assert_contains "$real_arch" '"dry_run": false' "session-archive --yes executes archive"
assert_contains "$real_arch" '"session": "old-sess"' "session-archive --yes reports archived session"
assert_file_absent "$arch_old_path" "expired checkpoint moved out of active dir"
assert_file_exists "$arch_slug_dir/archive/old-sess.md" "expired checkpoint moved into archive/"
assert_contains "$(cat "$arch_slug_dir/archive/old-sess.md")" "Expired v1" "archived checkpoint content preserved"
assert_file_exists "$arch_fresh_path" "fresh checkpoint remains active"

# Collision disambiguation preserves existing archived file
printf '## Doing\nExpired v2\n\n## Next\nSecond archive\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session old-sess --expected missing >"$tmp/arch-old2.out"
python3 - "$arch_old_path" <<'PYARCH2'
import os, sys, time
old_ts = time.time() - (25 * 86400)
os.utime(sys.argv[1], (old_ts, old_ts))
PYARCH2
coll_arch=$(python3 "$runtime" session-archive --cwd "$tmp/repo" --yes)
coll_dest=$(printf '%s' "$coll_arch" | python3 -c 'import json,sys; print(json.load(sys.stdin)["archived"][0]["destination"])')
assert_contains "$(cat "$arch_slug_dir/archive/old-sess.md")" "Expired v1" "collision disambiguation preserves first archived file"
assert_file_exists "$coll_dest" "collision writes disambiguated archive file"
assert_contains "$(cat "$coll_dest")" "Expired v2" "disambiguated archive file holds second version"

# J2: symlink inside archive/ fails BEFORE moving earlier valid expired checkpoint (zero mutations)
printf '## Doing\nA expired\n\n## Next\nMove\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session a-zero --expected missing >"$tmp/az.out"
printf '## Doing\nB expired\n\n## Next\nMove\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session b-zero --expected missing >"$tmp/bz.out"
az_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/az.out")
bz_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/bz.out")
python3 - "$az_path" "$bz_path" <<'PYJ2'
import os, sys, time
old = time.time() - 20 * 86400
for p in sys.argv[1:]:
    os.utime(p, (old, old))
PYJ2
ln -s "$tmp/repo/file" "$arch_slug_dir/archive/b-zero.md"
if python3 "$runtime" session-archive --cwd "$tmp/repo" --yes >"$tmp/j2.out" 2>&1; then
  j2_rc=0
else
  j2_rc=$?
fi
assert_eq "2" "$j2_rc" "session-archive refuses symlinked destination inside archive/"
assert_file_exists "$az_path" "symlinked archive destination causes zero mutations on earlier sessions"
assert_file_absent "$arch_slug_dir/archive/a-zero.md" "earlier session was not copied into archive/"
rm -f "$arch_slug_dir/archive/b-zero.md"

# Hard-link source refusal with zero mutations
ln "$az_path" "$arch_slug_dir/hardlink-src.md"
if python3 "$runtime" session-archive --cwd "$tmp/repo" --yes >"$tmp/hl.out" 2>&1; then
  hl_rc=0
else
  hl_rc=$?
fi
assert_eq "2" "$hl_rc" "session-archive refuses hard-linked source checkpoint"
assert_file_exists "$bz_path" "hard-linked source refusal moves nothing"
rm -f "$arch_slug_dir/hardlink-src.md"

# J3: unlink failure during archive leaves origin st_nlink == 1 (never poisons safe_file)
j3_res=$(HOME="$arch_home" python3 - "$runtime" "$tmp/repo" "$az_path" <<'PYJ3'
import argparse, importlib.util, os, pathlib, sys
spec = importlib.util.spec_from_file_location("sq", sys.argv[1])
sq = importlib.util.module_from_spec(spec); spec.loader.exec_module(sq)
orig = os.unlink
def boom(p):
    if str(p) == sys.argv[3]:
        raise PermissionError("simulated unlink fail")
    return orig(p)
os.unlink = boom
try:
    sq.session_archive(argparse.Namespace(cwd=sys.argv[2], max_age_days=None, yes=True))
except PermissionError:
    pass
finally:
    os.unlink = orig
st = pathlib.Path(sys.argv[3]).lstat()
print(st.st_nlink)
PYJ3
)
assert_eq "1" "$j3_res" "failed unlink during session-archive keeps origin st_nlink == 1"
rm -f "$az_path" "$bz_path"

# J4: concurrent safe_owned_tree(..., create=True) tolerates FileExistsError race
j4_res=$(python3 - "$runtime" "$tmp/race-home" <<'PYJ4'
import importlib.util, os, pathlib, sys, threading
spec = importlib.util.spec_from_file_location("sq", sys.argv[1])
sq = importlib.util.module_from_spec(spec); spec.loader.exec_module(sq)
os.environ["HOME"] = sys.argv[2]
target = pathlib.Path(sys.argv[2]) / ".squirrel" / "checkpoints" / "codex-sessions-v1" / "proj" / "archive"
target.parent.mkdir(parents=True, exist_ok=True)
bar = threading.Barrier(2)
errs = []
orig = pathlib.Path.mkdir
def raced(self, *a, **kw):
    if self == target:
        bar.wait(timeout=2)
    return orig(self, *a, **kw)
pathlib.Path.mkdir = raced
def run():
    try:
        sq.safe_owned_tree(target, create=True)
    except Exception as exc:
        errs.append(repr(exc))
try:
    t1 = threading.Thread(target=run); t2 = threading.Thread(target=run)
    t1.start(); t2.start(); t1.join(); t2.join()
finally:
    pathlib.Path.mkdir = orig
print("ok" if not errs else ",".join(errs))
PYJ4
)
assert_eq "ok" "$j4_res" "concurrent safe_owned_tree create=True handles mkdir race"

# J8: 501 orphan .md.lock files do not starve session-archive or session-list
j8_home="$tmp/j8-home"
mkdir -p "$j8_home"
export HOME="$j8_home"
printf '## Doing\nStill found\n\n## Next\nArchive\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session live-target --expected missing >"$tmp/j8.out"
j8_path=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/j8.out")
python3 - "$j8_path" <<'PYJ8'
import os, pathlib, sys, time
p = pathlib.Path(sys.argv[1])
old = time.time() - 20 * 86400
os.utime(p, (old, old))
for i in range(501):
    (p.parent / f"dead-{i:04d}.md.lock").write_text("")
PYJ8
j8_arch=$(python3 "$runtime" session-archive --cwd "$tmp/repo")
assert_contains "$j8_arch" '"session": "live-target"' "session-archive still finds .md checkpoint past 501 orphan .md.lock files"
assert_contains "$j8_arch" '"truncated": false' "501 orphan .md.lock files do not prematurely truncate session-archive"
j8_list=$(python3 "$runtime" session-list --cwd "$tmp/repo")
assert_contains "$j8_list" '"session": "live-target"' "session-list still finds .md checkpoint past 501 orphan .md.lock files"

# J9 + S1: unreadable/duplicate profile.md fails closed in session-archive with actionable workaround
printf 'checkpoint_max_age_days: 1\ncheckpoint_max_age_days: 30\n' >"$j8_home/.squirrel/profile.md"
if python3 "$runtime" session-archive --cwd "$tmp/repo" >"$tmp/s1.out" 2>&1; then
  s1_rc=0
else
  s1_rc=$?
fi
assert_eq "2" "$s1_rc" "session-archive fails closed on duplicate checkpoint_max_age_days in profile.md"
printf 'checkpoint_max_age_days: 7\n' >"$j8_home/.squirrel/profile.md"
chmod 000 "$j8_home/.squirrel/profile.md"
if python3 "$runtime" session-archive --cwd "$tmp/repo" >"$tmp/j9.out" 2>&1; then
  j9_rc=0
else
  j9_rc=$?
fi
j9_err=$(cat "$tmp/j9.out")
chmod 600 "$j8_home/.squirrel/profile.md"
assert_eq "2" "$j9_rc" "session-archive fails closed when profile.md is unreadable"
assert_contains "$j9_err" "--max-age-days" "unreadable profile.md error suggests --max-age-days workaround"
assert_contains "$(python3 "$runtime" session-archive --cwd "$tmp/repo" --max-age-days 14)" '"session": "live-target"' "explicit --max-age-days bypasses unreadable profile.md"
export HOME="$home"

# ==========================================================================
# Issue #21: Canonical hoard project identity, worktrees, GIT_* isolation,
# UTF-8/root parity, and safe copy-only hoard-reconcile.
# ==========================================================================
i21_home="$tmp/i21-home"
mkdir -p "$i21_home"
export HOME="$i21_home"

# 1. Main checkout, subdir, 2 linked worktrees, symlink, same-basename second repo, non-Git, bare, submodule.
i21_root="$tmp/i21"
mkdir -p "$i21_root/dir1/same-app/sub/deep" "$i21_root/dir2/same-app" "$i21_root/nogit/sub" "$i21_root/wts"
git init -q "$i21_root/dir1/same-app"
git -C "$i21_root/dir1/same-app" config user.email tests@example.invalid
git -C "$i21_root/dir1/same-app" config user.name "Squirrel Tests"
printf 'one\n' >"$i21_root/dir1/same-app/f"
git -C "$i21_root/dir1/same-app" add f
git -C "$i21_root/dir1/same-app" commit -qm init
git -C "$i21_root/dir1/same-app" worktree add -q -b wt-one "$i21_root/wts/wt-one"
git -C "$i21_root/dir1/same-app" worktree add -q -b wt-two "$i21_root/wts/wt-two"
ln -s "$i21_root/dir1/same-app" "$i21_root/sym-same-app"

git init -q "$i21_root/dir2/same-app"
git -C "$i21_root/dir2/same-app" config user.email tests@example.invalid
git -C "$i21_root/dir2/same-app" config user.name "Squirrel Tests"
printf 'two\n' >"$i21_root/dir2/same-app/f"
git -C "$i21_root/dir2/same-app" add f
git -C "$i21_root/dir2/same-app" commit -qm init

git init -q --bare "$i21_root/bare-proj.git"
mkdir -p "$i21_root/sub-origin"
git init -q "$i21_root/sub-origin"
git -C "$i21_root/sub-origin" config user.email tests@example.invalid
git -C "$i21_root/sub-origin" config user.name "Squirrel Tests"
printf 'sub\n' >"$i21_root/sub-origin/s"
git -C "$i21_root/sub-origin" add s
git -C "$i21_root/sub-origin" commit -qm init
git -C "$i21_root/dir1/same-app" -c protocol.file.allow=always submodule add -q "$i21_root/sub-origin" vendor/sub

# Dry-run on nonexistent hoard is strictly read-only (creates nothing under HOME/.squirrel).
dry_empty=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app")
assert_file_absent "$i21_home/.squirrel" "hoard-reconcile dry-run creates nothing when ~/.squirrel is absent"
assert_contains "$dry_empty" '"dry_run": true' "hoard-reconcile defaults to dry-run"
assert_contains "$dry_empty" '"source_preserved": true' "hoard-reconcile declares source_preserved"
assert_contains "$dry_empty" '"via": "git-common-dir"' "Git repo resolves via git-common-dir"

# Same canonical project slug across root, subdir, 2 worktrees, and symlink.
slug_root=$(python3 -c 'import json,sys; print(json.loads(sys.argv[1])["canonical"]["slug"])' "$dry_empty")
slug_sub=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app/sub/deep" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slug_wt1=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/wts/wt-one" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slug_wt2=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/wts/wt-two" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slug_sym=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/sym-same-app" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slug_other=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir2/same-app" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slug_nogit=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/nogit" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slug_nogit_sub=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/nogit/sub" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slug_bare=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/bare-proj.git" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slug_submod=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app/vendor/sub" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')

assert_eq "$slug_root" "$slug_sub" "Issue #21: subdir shares canonical hoard slug with repo root"
assert_eq "$slug_root" "$slug_wt1" "Issue #21: worktree 1 shares canonical hoard slug with repo root"
assert_eq "$slug_root" "$slug_wt2" "Issue #21: worktree 2 shares canonical hoard slug with repo root"
assert_eq "$slug_root" "$slug_sym" "Issue #21: symlinked repo path shares canonical hoard slug"
assert_eq "yes" "$([ "$slug_root" != "$slug_other" ] && echo yes || echo no)" "Issue #21: two repos with same basename never collide"
assert_eq "yes" "$([ "$slug_nogit" != "$slug_nogit_sub" ] && echo yes || echo no)" "Issue #21: non-Git root and subdir resolve to distinct canonical cwd layers"
assert_contains "$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/nogit")" '"via": "canonical-cwd"' "Issue #21: non-Git directory resolves via canonical-cwd"
assert_eq "yes" "$([ "$slug_root" != "$slug_bare" ] && echo yes || echo no)" "Issue #21: bare repo has distinct hoard slug"
assert_eq "yes" "$([ "$slug_root" != "$slug_submod" ] && echo yes || echo no)" "Issue #21: Git submodule has distinct hoard slug from parent repo"

# Writing from wt1 is found from wt2 and root, and never leaks to same-basename dir2/same-app.
printf 'Worktree shared rule.\n' | python3 "$runtime" memory-write --scope project --cwd "$i21_root/wts/wt-one" --title 'wt shared decision' --type decision --importance 4 --tags 'wt' --source 'test' --source-date 2026-12-21 >"$tmp/i21-write.out"
assert_contains "$(python3 "$runtime" search --scope project --cwd "$i21_root/wts/wt-two" --query 'shared' --limit 5)" 'wt shared decision' "Issue #21: memory written in worktree 1 is found in worktree 2"
assert_not_contains "$(python3 "$runtime" search --scope project --cwd "$i21_root/dir2/same-app" --query 'shared' --limit 5)" 'wt shared decision' "Issue #21: memory does not leak into same-basename sibling repo"

# 2. Git discovery env pollution (GIT_DIR, GIT_WORK_TREE, GIT_COMMON_DIR, GIT_CEILING_DIRECTORIES,
#    GIT_OBJECT_DIRECTORY) does not hijack identity, checkpoints, or hoard.
polluted_id=$(GIT_DIR="$i21_root/dir2/same-app/.git" GIT_WORK_TREE="$i21_root/dir2/same-app" GIT_COMMON_DIR="$i21_root/dir2/same-app/.git" GIT_CEILING_DIRECTORIES="$i21_root/dir1/same-app" GIT_OBJECT_DIRECTORY="$i21_root/no-such-obj" python3 "$runtime" identity --cwd "$i21_root/dir1/same-app/sub/deep")
clean_id=$(python3 "$runtime" identity --cwd "$i21_root/dir1/same-app")
assert_eq "$clean_id" "$polluted_id" "Issue #21: Git discovery env overrides do not hijack project_identity"
polluted_slug=$(GIT_DIR="$i21_root/dir2/same-app/.git" GIT_WORK_TREE="$i21_root/dir2/same-app" GIT_COMMON_DIR="$i21_root/dir2/same-app/.git" GIT_CEILING_DIRECTORIES="$i21_root/dir1/same-app" GIT_OBJECT_DIRECTORY="$i21_root/no-such-obj" python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app/sub/deep" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
assert_eq "$slug_root" "$polluted_slug" "Issue #21: Git discovery env overrides do not hijack hoard_project_slug"
polluted_search=$(GIT_DIR="$i21_root/dir2/same-app/.git" GIT_WORK_TREE="$i21_root/dir2/same-app" GIT_COMMON_DIR="$i21_root/dir2/same-app/.git" GIT_CEILING_DIRECTORIES="$i21_root/dir1/same-app" GIT_OBJECT_DIRECTORY="$i21_root/no-such-obj" python3 "$runtime" search --scope project --cwd "$i21_root/dir1/same-app/sub/deep" --query 'shared' --limit 5)
assert_contains "$polluted_search" 'wt shared decision' "Issue #21: search ignores polluted Git env vars and stays in repo 1"

# 3. UTF-8 basename parity across LC_ALL=C and probed UTF-8 locale + root '/' parity with load-profile.sh.
i21_utf8_loc=""
if command -v locale >/dev/null 2>&1; then
  for cand_loc in en_US.UTF-8 C.UTF-8 C.utf8 pt_BR.UTF-8; do
    if locale -a 2>/dev/null | grep -qxF "$cand_loc"; then
      i21_utf8_loc=$cand_loc
      break
    fi
  done
  if [ -z "$i21_utf8_loc" ]; then
    i21_utf8_loc=$(locale -a 2>/dev/null | grep -iE '\.utf-?8$' | head -n 1) || i21_utf8_loc=""
  fi
fi
[ -n "$i21_utf8_loc" ] || i21_utf8_loc="C.UTF-8"

i21_utf8="$i21_root/projeto-ação"
mkdir -p "$i21_utf8"
git init -q "$i21_utf8"
utf8_codex_c=$(LC_ALL=C python3 "$runtime" hoard-reconcile --cwd "$i21_utf8" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
utf8_codex_u=$(LC_ALL="$i21_utf8_loc" python3 "$runtime" hoard-reconcile --cwd "$i21_utf8" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
utf8_claude_c=$(printf '{"session_id":"s-u","cwd":"%s","source":"startup"}' "$i21_utf8" | LC_ALL=C HOME="$i21_home" sh "$repo_root/scripts/load-profile.sh" | python3 -c 'import json,pathlib,sys; ctx=json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]; print(pathlib.Path([l.split(": ",1)[1] for l in ctx.splitlines() if l.startswith("Project checkpoint directory: ")][0]).name)')
utf8_claude_u=$(printf '{"session_id":"s-u","cwd":"%s","source":"startup"}' "$i21_utf8" | LC_ALL="$i21_utf8_loc" HOME="$i21_home" sh "$repo_root/scripts/load-profile.sh" | python3 -c 'import json,pathlib,sys; ctx=json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]; print(pathlib.Path([l.split(": ",1)[1] for l in ctx.splitlines() if l.startswith("Project checkpoint directory: ")][0]).name)')
assert_eq "$utf8_codex_c" "$utf8_codex_u" "Issue #21: UTF-8 hoard slug is invariant across LC_ALL=C and $i21_utf8_loc"
assert_eq "$utf8_claude_c" "$utf8_codex_c" "Issue #21: UTF-8 hoard slug matches Claude load-profile.sh under LC_ALL=C"
assert_eq "$utf8_claude_u" "$utf8_codex_c" "Issue #21: UTF-8 hoard slug matches Claude load-profile.sh under $i21_utf8_loc"
slash_codex=$(python3 "$runtime" hoard-reconcile --cwd "/" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')
slash_claude=$(printf '{"session_id":"s-r","cwd":"/","source":"startup"}' | HOME="$i21_home" sh "$repo_root/scripts/load-profile.sh" | python3 -c 'import json,pathlib,sys; ctx=json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]; print(pathlib.Path([l.split(": ",1)[1] for l in ctx.splitlines() if l.startswith("Project checkpoint directory: ")][0]).name)')
assert_eq "$slash_claude" "$slash_codex" "Issue #21: root '/' slug matches Claude load-profile.sh"
assert_contains "$slash_codex" "root-" "Issue #21: root '/' slug uses root- prefix"

# 4. hoard-reconcile: legacy discovery (worktree, subdir, UTF-8 char-wise), dry-run, copy-only --yes,
#    idempotency, conflict preservation (no-clobber), and sibling-repo isolation.
wt1_canon=$(cd "$i21_root/wts/wt-one" && pwd -P)
sub_canon=$(cd "$i21_root/dir1/same-app/sub" && pwd -P)
wt1_legacy_slug=$(printf '%s' "$wt1_canon" | cksum | awk -v base="$(basename "$wt1_canon")" '{print base "-" $1}')
sub_legacy_slug=$(printf '%s' "$sub_canon" | cksum | awk -v base="$(basename "$sub_canon")" '{print base "-" $1}')

mkdir -p "$i21_home/.squirrel/hoard/projects/$wt1_legacy_slug" "$i21_home/.squirrel/hoard/projects/$sub_legacy_slug" "$i21_home/.squirrel/hoard/projects/$slug_other"
cat >"$i21_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260801T000000Z-from-wt.md" <<'EOF'
---
type: decision
importance: 4
tags: legacy, worktree
created: 20260801T000000Z
last_used: 20260801T000000Z
uses: 0
status: active
superseded_by:
title: legacy worktree memory
---
Recorded before worktree unification.
EOF
cat >"$i21_home/.squirrel/hoard/projects/$sub_legacy_slug/20260802T000000Z-from-sub.md" <<'EOF'
---
type: reference
importance: 3
tags: legacy, subdir
created: 20260802T000000Z
last_used: 20260802T000000Z
uses: 0
status: active
superseded_by:
title: legacy subdir memory
---
Recorded inside a subdirectory.
EOF
cat >"$i21_home/.squirrel/hoard/projects/$slug_other/20260803T000000Z-other-repo.md" <<'EOF'
---
type: decision
importance: 5
tags: other
created: 20260803T000000Z
last_used: 20260803T000000Z
uses: 0
status: active
superseded_by:
title: other same-basename repo memory
---
Belongs strictly to dir2/same-app.
EOF
# Seed a conflicting file with the same filename in canonical dest and wt1 legacy dir.
cat >"$i21_home/.squirrel/hoard/projects/$slug_root/20260804T000000Z-conflict.md" <<'EOF'
---
type: decision
importance: 4
tags: conflict
created: 20260804T000000Z
last_used: 20260804T000000Z
uses: 0
status: active
superseded_by:
title: canonical conflict version
---
Canonical body must survive.
EOF
cat >"$i21_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260804T000000Z-conflict.md" <<'EOF'
---
type: decision
importance: 4
tags: conflict
created: 20260804T000000Z
last_used: 20260804T000000Z
uses: 0
status: active
superseded_by:
title: legacy conflict version
---
Legacy body must not clobber canonical.
EOF

# Normal search excludes legacy dirs before reconciliation (canonical scope precedes retrieval).
pre_search=$(python3 "$runtime" search --scope project --cwd "$i21_root/dir1/same-app/sub/deep" --query 'legacy' --limit 10)
assert_not_contains "$pre_search" 'legacy worktree memory' "Issue #21: normal search does not silently merge legacy worktree dir"
assert_not_contains "$pre_search" 'legacy subdir memory' "Issue #21: normal search does not silently merge legacy subdir dir"

# Dry-run discovers wt1 + ancestor subdir, excludes dir2/same-app, mutates nothing.
rec_dry=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app/sub/deep")
assert_contains "$rec_dry" "$wt1_legacy_slug" "Issue #21: dry-run discovers linked worktree legacy slug"
assert_contains "$rec_dry" "$sub_legacy_slug" "Issue #21: dry-run discovers ancestor subdir legacy slug"
assert_not_contains "$rec_dry" "$slug_other" "Issue #21: dry-run never discovers unrelated same-basename repo"
rec_dry_check=$(python3 - "$rec_dry" <<'PYDRY'
import json, sys
data = json.loads(sys.argv[1])
conflict_rows = [row for row in data["conflicts"] if row["id"] == "20260804T000000Z-conflict"]
copied_ids = [row["id"] for row in data["copied"]]
print("ok" if len(conflict_rows) == 1 and conflict_rows[0]["conflict_scope"] == "destination" and "20260804T000000Z-conflict" not in copied_ids else "bad")
PYDRY
)
assert_eq "ok" "$rec_dry_check" "Issue #21: dry-run reports filename conflict in conflicts[] with conflict_scope=destination"
assert_file_absent "$i21_home/.squirrel/hoard/projects/$slug_root/20260801T000000Z-from-wt.md" "Issue #21: dry-run does not copy worktree memory"

# Real run (--yes): copies non-conflicting memories, preserves sources, preserves canonical on conflict.
rec_yes=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app/sub/deep" --yes)
assert_contains "$rec_yes" '"dry_run": false' "Issue #21: --yes executes reconciliation"
assert_file_exists "$i21_home/.squirrel/hoard/projects/$slug_root/20260801T000000Z-from-wt.md" "Issue #21: --yes copies worktree legacy memory into canonical layer"
assert_file_exists "$i21_home/.squirrel/hoard/projects/$slug_root/20260802T000000Z-from-sub.md" "Issue #21: --yes copies subdir legacy memory into canonical layer"
assert_file_exists "$i21_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260801T000000Z-from-wt.md" "Issue #21: --yes preserves legacy worktree source file intact"
assert_file_exists "$i21_home/.squirrel/hoard/projects/$sub_legacy_slug/20260802T000000Z-from-sub.md" "Issue #21: --yes preserves legacy subdir source file intact"
assert_contains "$(cat "$i21_home/.squirrel/hoard/projects/$slug_root/20260804T000000Z-conflict.md")" "Canonical body must survive." "Issue #21: --yes never clobbers conflicting canonical file"
assert_file_absent "$i21_home/.squirrel/hoard/projects/$slug_root/20260803T000000Z-other-repo.md" "Issue #21: --yes never copies from unrelated same-basename repo"

# Reconciled memories are searchable in both Codex helper and Claude hoard-search.sh.
post_search=$(python3 "$runtime" search --scope project --cwd "$i21_root/wts/wt-two" --query 'legacy' --limit 10)
assert_contains "$post_search" 'legacy worktree memory' "Issue #21: reconciled worktree memory is searchable from wt2"
assert_contains "$post_search" 'legacy subdir memory' "Issue #21: reconciled subdir memory is searchable from wt2"
claude_post=$(HOME="$i21_home" sh "$repo_root/scripts/hoard-search.sh" --slug "$slug_root" -- legacy)
assert_contains "$claude_post" 'legacy worktree memory' "Issue #21: Claude hoard-search.sh reads reconciled memories"

# Idempotency: second --yes copies nothing and marks previously copied files identical.
rec_again=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app/sub/deep" --yes)
rec_again_check=$(python3 - "$rec_again" <<'PYIDEM'
import json, sys
data = json.loads(sys.argv[1])
ident_ids = {row["id"] for row in data["identical"]}
print("ok" if data["copied"] == [] and "20260801T000000Z-from-wt" in ident_ids and "20260802T000000Z-from-sub" in ident_ids else "bad")
PYIDEM
)
assert_eq "ok" "$rec_again_check" "Issue #21: repeated hoard-reconcile --yes is idempotent and places prior copies in identical[]"

# Legacy UTF-8 char-wise slug is discovered and reconciled cleanly.
utf8_canon=$(cd "$i21_utf8" && pwd -P)
utf8_crc=$(printf '%s' "$utf8_canon" | cksum | awk '{print $1}')
utf8_legacy_char="projeto-a--o-$utf8_crc"
mkdir -p "$i21_home/.squirrel/hoard/projects/$utf8_legacy_char"
cat >"$i21_home/.squirrel/hoard/projects/$utf8_legacy_char/20260805T000000Z-utf8-mem.md" <<'EOF'
---
type: reference
importance: 3
tags: utf8
created: 20260805T000000Z
last_used: 20260805T000000Z
uses: 0
status: active
superseded_by:
title: legacy utf8 memory
---
Stored under char-wise UTF-8 slug.
EOF
rec_utf8=$(python3 "$runtime" hoard-reconcile --cwd "$i21_utf8" --yes)
assert_contains "$rec_utf8" '"reason": "legacy-utf8-locale"' "Issue #21: discovers pre-LC_ALL=C UTF-8 legacy slug"
assert_file_exists "$i21_home/.squirrel/hoard/projects/$utf8_codex_c/20260805T000000Z-utf8-mem.md" "Issue #21: copies legacy UTF-8 memory into canonical byte-wise slug"

# 5. Security guards: refuse symlink dir, hard-linked .md, and pending .codex-supersession.json.
sec_home="$tmp/i21-sec-home"
mkdir -p "$sec_home/.squirrel/hoard/projects" "$tmp/i21-ext"
export HOME="$sec_home"
ln -s "$tmp/i21-ext" "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-sec.out" 2>&1; then sec_res=unexpected; else sec_res=$(cat "$tmp/i21-sec.out"); fi
assert_contains "$sec_res" "refusing symlink directory" "Issue #21: hoard-reconcile refuses symlinked legacy directory"
rm -f "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug"

mkdir -p "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug"
printf 'hardlinked\n' >"$tmp/i21-ext/hl.md"
ln "$tmp/i21-ext/hl.md" "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260806T000000Z-hl.md"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-hl.out" 2>&1; then hl_res=unexpected; else hl_res=$(cat "$tmp/i21-hl.out"); fi
assert_contains "$hl_res" "refusing hard-linked file" "Issue #21: hoard-reconcile refuses hard-linked memory file"
assert_file_absent "$sec_home/.squirrel/hoard/projects/$slug_root" "Issue #21: failed pre-validation leaves canonical dir untouched"
rm -f "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260806T000000Z-hl.md"

printf '{}\n' >"$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/.codex-supersession.json"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-jrn.out" 2>&1; then jrn_res=unexpected; else jrn_res=$(cat "$tmp/i21-jrn.out"); fi
assert_contains "$jrn_res" "pending supersession journal" "Issue #21: hoard-reconcile refuses layer with pending supersession journal"
rm -f "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/.codex-supersession.json"

# Symlinked .md file inside legacy dir and symlinked dest_dir are refused with zero writes.
printf 'target\n' >"$tmp/i21-ext/sym.md"
ln -s "$tmp/i21-ext/sym.md" "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260807T000000Z-sym.md"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-symf.out" 2>&1; then symf_res=unexpected; else symf_res=$(cat "$tmp/i21-symf.out"); fi
assert_contains "$symf_res" "refusing non-regular file or symlink" "Issue #21: hoard-reconcile refuses symlinked .md file"
rm -f "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260807T000000Z-sym.md"

ln -s "$tmp/i21-ext" "$sec_home/.squirrel/hoard/projects/$slug_root"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-sdest.out" 2>&1; then sdest_res=unexpected; else sdest_res=$(cat "$tmp/i21-sdest.out"); fi
assert_contains "$sdest_res" "refusing symlink directory" "Issue #21: hoard-reconcile refuses symlinked canonical dest_dir"
rm -f "$sec_home/.squirrel/hoard/projects/$slug_root"

# Oversized .md file (> 1 MiB) is refused cleanly before any write.
python3 -c 'import pathlib,sys; pathlib.Path(sys.argv[1]).write_bytes(b"a" * (1024 * 1024 + 10))' "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260808T000000Z-big.md"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-big.out" 2>&1; then big_res=unexpected; else big_res=$(cat "$tmp/i21-big.out"); fi
assert_contains "$big_res" "exceeds 1048576 bytes" "Issue #21: hoard-reconcile refuses oversized .md file"
rm -f "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260808T000000Z-big.md"

# FIFO (named pipe) in legacy layer and direct _open_safe_readonly fail closed without blocking.
fifo_md="$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260808T000001Z-fifo.md"
mkfifo "$fifo_md"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-fifo.out" 2>&1; then fifo_res=unexpected; else fifo_res=$(cat "$tmp/i21-fifo.out"); fi
assert_contains "$fifo_res" "refusing non-regular file or symlink" "Issue #21: hoard-reconcile refuses FIFO in legacy layer without blocking"
assert_file_absent "$sec_home/.squirrel/hoard/projects/$slug_root" "Issue #21: FIFO failure leaves canonical dir untouched"
fifo_direct=$(python3 - "$runtime" "$fifo_md" <<'PYFIFO'
import importlib.util, pathlib, sys
spec = importlib.util.spec_from_file_location("sq_fifo", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
try:
    mod._open_safe_readonly(pathlib.Path(sys.argv[2]))
    print("unexpected")
except mod.StateError as exc:
    print(str(exc))
PYFIFO
)
assert_contains "$fifo_direct" "refusing non-regular file or symlink" "Issue #21: _open_safe_readonly rejects FIFO via O_NONBLOCK + S_ISREG without blocking"
rm -f "$fifo_md"

# Pre-validation on dest_dir and .codex-write.lock (pending journal, symlinked lock, symlinked colliding dest .md).
printf -- '---\ntitle: valid\n---\nbody\n' >"$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260808T000002Z-ok.md"
ln -s "$tmp/i21-ext/sym.md" "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/.codex-write.lock"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-candlock.out" 2>&1; then candlock_res=unexpected; else candlock_res=$(cat "$tmp/i21-candlock.out"); fi
assert_contains "$candlock_res" "refusing non-regular file or symlink" "Issue #21: hoard-reconcile refuses symlinked .codex-write.lock in legacy dir"
rm -f "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/.codex-write.lock"

mkdir -p "$sec_home/.squirrel/hoard/projects/$slug_root"
printf '{}\n' >"$sec_home/.squirrel/hoard/projects/$slug_root/.codex-supersession.json"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-destjrn.out" 2>&1; then destjrn_res=unexpected; else destjrn_res=$(cat "$tmp/i21-destjrn.out"); fi
assert_contains "$destjrn_res" "pending supersession journal" "Issue #21: hoard-reconcile refuses pending supersession journal in dest_dir"
rm -f "$sec_home/.squirrel/hoard/projects/$slug_root/.codex-supersession.json"

ln -s "$tmp/i21-ext/sym.md" "$sec_home/.squirrel/hoard/projects/$slug_root/.codex-write.lock"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-destlock.out" 2>&1; then destlock_res=unexpected; else destlock_res=$(cat "$tmp/i21-destlock.out"); fi
assert_contains "$destlock_res" "refusing non-regular file or symlink" "Issue #21: hoard-reconcile refuses symlinked .codex-write.lock in dest_dir"
rm -f "$sec_home/.squirrel/hoard/projects/$slug_root/.codex-write.lock"

ln -s "$tmp/i21-ext/sym.md" "$sec_home/.squirrel/hoard/projects/$slug_root/20260808T000002Z-ok.md"
if python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" --yes >"$tmp/i21-destsym.out" 2>&1; then destsym_res=unexpected; else destsym_res=$(cat "$tmp/i21-destsym.out"); fi
assert_contains "$destsym_res" "refusing non-regular file or symlink" "Issue #21: hoard-reconcile refuses symlinked colliding file in dest_dir"
rm -f "$sec_home/.squirrel/hoard/projects/$slug_root/20260808T000002Z-ok.md" "$sec_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260808T000002Z-ok.md"

# 6. Additional coverage (F6/F9/F10): trailing-space worktree, non-canonical-cwd, legacy x legacy
#    conflict, global file truncation cap (501 files), and fail-closed when git is missing.
edge_home="$tmp/i21-edge-home"
mkdir -p "$edge_home/.squirrel/hoard/projects"
export HOME="$edge_home"

wt_sp="$i21_root/wts/wt space "
git -C "$i21_root/dir1/same-app" worktree add -q -b wt-space "$wt_sp"
wt_sp_canon=$(cd "$wt_sp" && pwd -P)
wt_sp_slug=$(python3 - "$wt_sp_canon" <<'PYSP'
import os, pathlib, re, subprocess, sys
p = sys.argv[1]
safe = re.sub(rb"[^A-Za-z0-9._-]", b"-", os.fsencode(pathlib.Path(p).name)).decode("ascii") or "root"
crc = subprocess.run(["cksum"], input=os.fsencode(p), check=True, stdout=subprocess.PIPE).stdout.decode("ascii").split()[0]
print(f"{safe}-{crc}")
PYSP
)
mkdir -p "$edge_home/.squirrel/hoard/projects/$wt_sp_slug"
printf '%s\n' '---' 'type: reference' 'importance: 3' 'tags: sp' 'created: 20260809T000000Z' 'last_used: 20260809T000000Z' 'uses: 0' 'status: active' 'superseded_by:' 'title: trailing space wt' '---' 'Space worktree body.' >"$edge_home/.squirrel/hoard/projects/$wt_sp_slug/20260809T000000Z-space.md"

# Non-canonical symlinked cwd discovery + legacy x legacy conflict between wt1 and wt2.
sym_raw_abs=$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$i21_root/sym-same-app")
sym_legacy_slug=$(python3 - "$sym_raw_abs" <<'PYSYM'
import os, pathlib, re, subprocess, sys
p = sys.argv[1]
safe = re.sub(rb"[^A-Za-z0-9._-]", b"-", os.fsencode(pathlib.Path(p).name)).decode("ascii") or "root"
crc = subprocess.run(["cksum"], input=os.fsencode(p), check=True, stdout=subprocess.PIPE).stdout.decode("ascii").split()[0]
print(f"{safe}-{crc}")
PYSYM
)
wt2_canon=$(cd "$i21_root/wts/wt-two" && pwd -P)
wt2_legacy_slug=$(printf '%s' "$wt2_canon" | cksum | awk -v base="$(basename "$wt2_canon")" '{print base "-" $1}')
mkdir -p "$edge_home/.squirrel/hoard/projects/$sym_legacy_slug" "$edge_home/.squirrel/hoard/projects/$wt1_legacy_slug" "$edge_home/.squirrel/hoard/projects/$wt2_legacy_slug"
printf '%s\n' '---' 'type: reference' 'importance: 3' 'tags: sym' 'created: 20260810T000000Z' 'last_used: 20260810T000000Z' 'uses: 0' 'status: active' 'superseded_by:' 'title: symlink cwd legacy' '---' 'From symlinked cwd.' >"$edge_home/.squirrel/hoard/projects/$sym_legacy_slug/20260810T000000Z-symcwd.md"
printf '%s\n' '---' 'type: decision' 'importance: 3' 'tags: dup' 'created: 20260811T000000Z' 'last_used: 20260811T000000Z' 'uses: 0' 'status: active' 'superseded_by:' 'title: dup v1' '---' 'Version one.' >"$edge_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260811T000000Z-dup.md"
printf '%s\n' '---' 'type: decision' 'importance: 3' 'tags: dup' 'created: 20260811T000000Z' 'last_used: 20260811T000000Z' 'uses: 0' 'status: active' 'superseded_by:' 'title: dup v2' '---' 'Version two.' >"$edge_home/.squirrel/hoard/projects/$wt2_legacy_slug/20260811T000000Z-dup.md"

edge_dry=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/sym-same-app")
assert_contains "$edge_dry" "$wt_sp_slug" "Issue #21: porcelain -z discovers linked worktree with trailing space"
assert_contains "$edge_dry" '"reason": "non-canonical-cwd"' "Issue #21: discovers non-canonical symlinked cwd legacy slug"
assert_contains "$edge_dry" '"conflict_scope": "legacy-candidate"' "Issue #21: dry-run classifies legacy x legacy collision distinctly"
edge_yes=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/sym-same-app" --yes)
assert_file_exists "$edge_home/.squirrel/hoard/projects/$slug_root/20260809T000000Z-space.md" "Issue #21: copies memory from trailing-space worktree"
assert_file_exists "$edge_home/.squirrel/hoard/projects/$slug_root/20260810T000000Z-symcwd.md" "Issue #21: copies memory from non-canonical symlinked cwd"
edge_yes_check=$(python3 - "$edge_yes" "$wt1_legacy_slug" "$wt2_legacy_slug" <<'PYEDGE'
import json, sys
data = json.loads(sys.argv[1])
wt1_slug, wt2_slug = sys.argv[2], sys.argv[3]
copied_dup = [r for r in data["copied"] if r["id"] == "20260811T000000Z-dup"]
conflict_dup = [r for r in data["conflicts"] if r["id"] == "20260811T000000Z-dup"]
ok = (
    len(copied_dup) == 1
    and copied_dup[0]["source_slug"] == wt1_slug
    and len(conflict_dup) == 1
    and conflict_dup[0]["source_slug"] == wt2_slug
    and conflict_dup[0]["conflict_scope"] == "legacy-candidate"
    and conflict_dup[0].get("conflict_with_slug") == wt1_slug
    and conflict_dup[0].get("conflict_with") == copied_dup[0]["source"]
)
print("ok" if ok else json.dumps({"copied": copied_dup, "conflicts": conflict_dup}))
PYEDGE
)
assert_eq "ok" "$edge_yes_check" "Issue #21: --yes reports legacy x legacy conflict in conflicts[] with conflict_scope=legacy-candidate and conflict_with metadata"
dup_disk=$(cat "$edge_home/.squirrel/hoard/projects/$slug_root/20260811T000000Z-dup.md")
assert_contains "$dup_disk" "Version one." "Issue #21: --yes preserves first legacy copy on disk during legacy x legacy conflict"
assert_not_contains "$dup_disk" "Version two." "Issue #21: --yes never overwrites first legacy copy with second conflicting legacy"

# 7. Discovery safety & completeness:
#    - prunable/reused worktree path pointing to another repo is ignored
#    - Git < 2.36 fallback from --porcelain -z to --porcelain discovers linked worktrees
#    - symlink + '..' in --cwd does not pull an unrelated directory as non-canonical-cwd
#    - ancestor-subdir works inside linked worktree, submodule, and --separate-git-dir
disc_home="$tmp/i21-disc-home"
mkdir -p "$disc_home/.squirrel/hoard/projects"
export HOME="$disc_home"

# 7a. Prunable / reused worktree path must never contaminate canonical repo.
wt_reused="$i21_root/wts/wt-reused"
git -C "$i21_root/dir1/same-app" worktree add -q -b wt-reused "$wt_reused"
rm -rf "$wt_reused"
# Recreate wt_reused as an unrelated Git repo at the exact same path.
mkdir -p "$wt_reused"
git init -q "$wt_reused"
wt_reused_canon=$(cd "$wt_reused" && pwd -P)
wt_reused_slug=$(printf '%s' "$wt_reused_canon" | cksum | awk -v base="$(basename "$wt_reused_canon")" '{print base "-" $1}')
mkdir -p "$disc_home/.squirrel/hoard/projects/$wt_reused_slug"
printf -- '---\ntitle: foreign reused wt\n---\nForeign repo memory.\n' >"$disc_home/.squirrel/hoard/projects/$wt_reused_slug/20260815T000000Z-foreign.md"
disc_reused=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app")
assert_not_contains "$disc_reused" "$wt_reused_slug" "Issue #21: prunable/reused worktree pointing to another repo is never discovered"

# 7b. Fallback to `git worktree list --porcelain` when Git rejects `-z` (Git < 2.36).
mkdir -p "$disc_home/.squirrel/hoard/projects/$wt1_legacy_slug"
printf -- '---\ntitle: fallback wt\n---\nFrom Git < 2.36 fallback.\n' >"$disc_home/.squirrel/hoard/projects/$wt1_legacy_slug/20260816T000000Z-fb.md"
fake_old_git="$tmp/i21-old-git"
mkdir -p "$fake_old_git"
real_git=$(command -v git)
cat >"$fake_old_git/git" <<EOF
#!/bin/sh
for arg in "\$@"; do
  if [ "\$arg" = "-z" ]; then
    echo "error: unknown switch 'z'" >&2
    exit 129
  fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$fake_old_git/git"
disc_oldgit=$(PATH="$fake_old_git:$PATH" python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app")
assert_contains "$disc_oldgit" "$wt1_legacy_slug" "Issue #21: falls back to git worktree list --porcelain when -z is unsupported"

# 7c. Symlink + '..' in --cwd must not add an unrelated lexical parent as non-canonical-cwd.
unrel_dir="$i21_root/unrelated-parent"
mkdir -p "$unrel_dir"
ln -s "$i21_root/dir1/same-app/sub" "$unrel_dir/link-to-sub"
unrel_canon=$(cd "$unrel_dir" && pwd -P)
unrel_slug=$(printf '%s' "$unrel_canon" | cksum | awk -v base="$(basename "$unrel_canon")" '{print base "-" $1}')
unrel_raw_abs=$(python3 -c 'import os,sys; print(os.path.abspath(sys.argv[1]))' "$unrel_dir")
unrel_raw_slug=$(printf '%s' "$unrel_raw_abs" | cksum | awk -v base="$(basename "$unrel_raw_abs")" '{print base "-" $1}')
mkdir -p "$disc_home/.squirrel/hoard/projects/$unrel_slug" "$disc_home/.squirrel/hoard/projects/$unrel_raw_slug"
printf -- '---\ntitle: unrelated\n---\nMust not be pulled.\n' >"$disc_home/.squirrel/hoard/projects/$unrel_slug/20260817T000000Z-unrel.md"
printf -- '---\ntitle: unrelated raw\n---\nMust not be pulled.\n' >"$disc_home/.squirrel/hoard/projects/$unrel_raw_slug/20260817T000001Z-unrel.md"
disc_dotdot=$(python3 "$runtime" hoard-reconcile --cwd "$unrel_dir/link-to-sub/..")
assert_not_contains "$disc_dotdot" "$unrel_slug" "Issue #21: symlink + '..' in --cwd does not pull unrelated lexical parent (canonical)"
assert_not_contains "$disc_dotdot" "$unrel_raw_slug" "Issue #21: symlink + '..' in --cwd does not pull unrelated lexical parent (raw)"

# 7d. ancestor-subdir works inside linked worktree, submodule, and --separate-git-dir.
mkdir -p "$i21_root/wts/wt-one/wt-mid/deep"
wt_mid_canon=$(cd "$i21_root/wts/wt-one/wt-mid" && pwd -P)
wt_mid_slug=$(printf '%s' "$wt_mid_canon" | cksum | awk -v base="$(basename "$wt_mid_canon")" '{print base "-" $1}')
mkdir -p "$disc_home/.squirrel/hoard/projects/$wt_mid_slug"
printf -- '---\ntitle: wt mid\n---\nFrom wt ancestor subdir.\n' >"$disc_home/.squirrel/hoard/projects/$wt_mid_slug/20260818T000000Z-wtmid.md"
disc_wt_sub=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/wts/wt-one/wt-mid/deep")
assert_contains "$disc_wt_sub" "$wt_mid_slug" "Issue #21: discovers ancestor-subdir inside linked worktree"

mkdir -p "$i21_root/dir1/same-app/vendor/sub/sm-mid/deep"
sm_root_canon=$(cd "$i21_root/dir1/same-app/vendor/sub" && pwd -P)
sm_mid_canon=$(cd "$i21_root/dir1/same-app/vendor/sub/sm-mid" && pwd -P)
sm_root_slug=$(printf '%s' "$sm_root_canon" | cksum | awk -v base="$(basename "$sm_root_canon")" '{print base "-" $1}')
sm_mid_slug=$(printf '%s' "$sm_mid_canon" | cksum | awk -v base="$(basename "$sm_mid_canon")" '{print base "-" $1}')
mkdir -p "$disc_home/.squirrel/hoard/projects/$sm_root_slug" "$disc_home/.squirrel/hoard/projects/$sm_mid_slug"
printf -- '---\ntitle: sm root\n---\nFrom submodule root.\n' >"$disc_home/.squirrel/hoard/projects/$sm_root_slug/20260819T000000Z-smroot.md"
printf -- '---\ntitle: sm mid\n---\nFrom submodule ancestor.\n' >"$disc_home/.squirrel/hoard/projects/$sm_mid_slug/20260819T000001Z-smmid.md"
disc_sm=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app/vendor/sub/sm-mid/deep")
assert_contains "$disc_sm" "$sm_mid_slug" "Issue #21: discovers ancestor-subdir inside Git submodule"
assert_contains "$disc_sm" "$sm_root_slug" "Issue #21: discovers submodule checkout root from nested subdir"

mkdir -p "$i21_root/sep-work"
git init -q --separate-git-dir "$i21_root/sep-gitdir" "$i21_root/sep-work"
mkdir -p "$i21_root/sep-work/sep-mid/deep"
sep_mid_canon=$(cd "$i21_root/sep-work/sep-mid" && pwd -P)
sep_mid_slug=$(printf '%s' "$sep_mid_canon" | cksum | awk -v base="$(basename "$sep_mid_canon")" '{print base "-" $1}')
mkdir -p "$disc_home/.squirrel/hoard/projects/$sep_mid_slug"
printf -- '---\ntitle: sep mid\n---\nFrom separate-git-dir ancestor.\n' >"$disc_home/.squirrel/hoard/projects/$sep_mid_slug/20260820T000000Z-sepmid.md"
disc_sep=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/sep-work/sep-mid/deep")
assert_contains "$disc_sep" "$sep_mid_slug" "Issue #21: discovers ancestor-subdir inside --separate-git-dir checkout"

# 8. Populated legacy-root-slug ('--<cksum>'), non-markdown skips, MAX_HOARD_RECONCILE_ENTRIES cap,
#    and live --yes drift/concurrency branches (missing, changed, FileExistsError, unlocked dest_dir race).
root_home="$tmp/i21-root-home"
root_crc=$(printf '/' | cksum | awk '{print $1}')
mkdir -p "$root_home/.squirrel/hoard/projects/--$root_crc"
printf -- '---\ntitle: legacy slash\n---\nStored under --<cksum>.\n' >"$root_home/.squirrel/hoard/projects/--$root_crc/20260821T000000Z-slash.md"
printf 'ignore me\n' >"$root_home/.squirrel/hoard/projects/--$root_crc/notes.txt"
printf 'hidden\n' >"$root_home/.squirrel/hoard/projects/--$root_crc/.hidden.md"
export HOME="$root_home"
root_rec=$(python3 "$runtime" hoard-reconcile --cwd "/" --yes)
root_rec_check=$(python3 - "$root_rec" <<'PYROOT'
import json, sys
data = json.loads(sys.argv[1])
cand_reasons = [c["reason"] for c in data["candidates"]]
copied_ids = [c["id"] for c in data["copied"]]
non_md = [s["source"] for s in data["skipped"] if s["reason"] == "non-markdown"]
ok = (
    "legacy-root-slug" in cand_reasons
    and copied_ids == ["20260821T000000Z-slash"]
    and any(p.endswith("notes.txt") for p in non_md)
    and any(p.endswith(".hidden.md") for p in non_md)
)
print("ok" if ok else json.dumps(data))
PYROOT
)
assert_eq "ok" "$root_rec_check" "Issue #21: reconciles populated legacy-root-slug (--<cksum>) and skips non-markdown/hidden entries"
assert_file_exists "$root_home/.squirrel/hoard/projects/root-$root_crc/20260821T000000Z-slash.md" "Issue #21: copies legacy-root-slug memory into root-<cksum>"

# Live --yes drift/concurrency + MAX_HOARD_RECONCILE_ENTRIES + dest_dir locking when planned_copies is empty.
live_check=$(python3 - "$runtime" "$i21_root/dir1/same-app" "$wt1_legacy_slug" "$slug_root" "$tmp/i21-live-home" <<'PYLIVE'
import contextlib, importlib.util, io, json, os, pathlib, sys, types

runtime_path, repo_cwd, wt_slug, dest_slug, live_home = sys.argv[1:6]
spec = importlib.util.spec_from_file_location("sq_live", runtime_path)
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

os.environ["HOME"] = live_home
projects = pathlib.Path(live_home) / ".squirrel" / "hoard" / "projects"
cand = projects / wt_slug
dest = projects / dest_slug
cand.mkdir(parents=True, exist_ok=True)

# 8a. missing, changed, FileExistsError (identical + conflict), and ok copy in one --yes run.
f_missing = cand / "20260822T000001Z-missing.md"
f_changed = cand / "20260822T000002Z-changed.md"
f_race_id = cand / "20260822T000003Z-race-id.md"
f_race_cf = cand / "20260822T000004Z-race-cf.md"
f_ok = cand / "20260822T000005Z-ok.md"
f_missing.write_text("---\ntitle: m\n---\nmissing\n", encoding="utf-8")
f_changed.write_text("---\ntitle: c\n---\noriginal\n", encoding="utf-8")
f_race_id.write_text("---\ntitle: ri\n---\nsame\n", encoding="utf-8")
f_race_cf.write_text("---\ntitle: rc\n---\nsource\n", encoding="utf-8")
f_ok.write_text("---\ntitle: ok\n---\nok\n", encoding="utf-8")

orig_locked = mod.locked
orig_atomic_create = mod.atomic_create
drift_done = {"ran": False}

class HookedLock(orig_locked):
    def __enter__(self):
        res = super().__enter__()
        if not drift_done["ran"] and self.path.parent == dest:
            drift_done["ran"] = True
            f_missing.unlink()
            f_changed.write_text("---\ntitle: c\n---\ndrifted\n", encoding="utf-8")
        return res

def hooked_atomic_create(path, data):
    if path.name == f_race_id.name:
        path.write_bytes(data)
    elif path.name == f_race_cf.name:
        path.write_bytes(b"---\ntitle: rc\n---\nconcurrent-dest\n")
    return orig_atomic_create(path, data)

mod.locked = HookedLock
mod.atomic_create = hooked_atomic_create
buf = io.StringIO()
with contextlib.redirect_stdout(buf):
    mod.hoard_reconcile(types.SimpleNamespace(cwd=repo_cwd, yes=True))
mod.locked = orig_locked
mod.atomic_create = orig_atomic_create

out = json.loads(buf.getvalue())
skipped_map = {r["id"]: r["reason"] for r in out["skipped"]}
copied_ids = [r["id"] for r in out["copied"]]
ident_ids = [r["id"] for r in out["identical"]]
conflict_map = {r["id"]: r["conflict_scope"] for r in out["conflicts"]}
assert skipped_map.get("20260822T000001Z-missing") == "missing", out
assert skipped_map.get("20260822T000002Z-changed") == "changed", out
assert ident_ids == ["20260822T000003Z-race-id"], out
assert conflict_map.get("20260822T000004Z-race-cf") == "destination", out
assert copied_ids == ["20260822T000005Z-ok"], out
assert not (dest / f_changed.name).exists(), "changed file must not be copied"
assert (dest / f_race_cf.name).read_text(encoding="utf-8").endswith("concurrent-dest\n")

# 8b. Empty planned_copies: dest_dir is STILL locked and checked for supersession even if it vanished.
cand2 = pathlib.Path(live_home + "-emptyplan") / ".squirrel" / "hoard" / "projects" / wt_slug
dest2 = pathlib.Path(live_home + "-emptyplan") / ".squirrel" / "hoard" / "projects" / dest_slug
cand2.mkdir(parents=True, exist_ok=True)
dest2.mkdir(parents=True, exist_ok=True)
(cand2 / "20260822T000006Z-same.md").write_text("---\ntitle: s\n---\nsame\n", encoding="utf-8")
(dest2 / "20260822T000006Z-same.md").write_text("---\ntitle: s\n---\nsame\n", encoding="utf-8")
os.environ["HOME"] = live_home + "-emptyplan"

locked_paths = []
orig_safe_owned = mod.safe_owned_tree
vanish_done = {"ran": False}
class TrackingLock(orig_locked):
    def __enter__(self):
        locked_paths.append(self.path)
        return super().__enter__()
def vanish_once(path, create=False):
    if not vanish_done["ran"] and path == dest2 and create:
        vanish_done["ran"] = True
        import shutil
        shutil.rmtree(dest2)
    return orig_safe_owned(path, create=create)

mod.locked = TrackingLock
mod.safe_owned_tree = vanish_once
buf2 = io.StringIO()
with contextlib.redirect_stdout(buf2):
    mod.hoard_reconcile(types.SimpleNamespace(cwd=repo_cwd, yes=True))
mod.locked = orig_locked
mod.safe_owned_tree = orig_safe_owned
assert (dest2 / ".codex-write.lock") in locked_paths, f"dest_dir lock skipped: {locked_paths}"

# 8c. MAX_HOARD_RECONCILE_ENTRIES cap marks truncated=true on non-md entries.
cap_home = live_home + "-cap"
cap_cand = pathlib.Path(cap_home) / ".squirrel" / "hoard" / "projects" / wt_slug
cap_cand.mkdir(parents=True, exist_ok=True)
for i in range(8):
    (cap_cand / f"junk-{i}.txt").write_text("x\n", encoding="utf-8")
os.environ["HOME"] = cap_home
orig_cap = mod.MAX_HOARD_RECONCILE_ENTRIES
mod.MAX_HOARD_RECONCILE_ENTRIES = 5
buf3 = io.StringIO()
with contextlib.redirect_stdout(buf3):
    mod.hoard_reconcile(types.SimpleNamespace(cwd=repo_cwd, yes=False))
mod.MAX_HOARD_RECONCILE_ENTRIES = orig_cap
out3 = json.loads(buf3.getvalue())
assert out3["truncated"] is True, out3
print("ok")
PYLIVE
)
assert_eq "ok" "$live_check" "Issue #21: live --yes drift/concurrency branches, empty-plan dest locking, and MAX_HOARD_RECONCILE_ENTRIES cap work"

# Truncation cap: > 500 .md files across legacy candidates sets truncated=true without OOM.
trunc_home="$tmp/i21-trunc-home"
mkdir -p "$trunc_home/.squirrel/hoard/projects/$wt1_legacy_slug"
export HOME="$trunc_home"
python3 - "$trunc_home/.squirrel/hoard/projects/$wt1_legacy_slug" <<'PYTRUNC'
import pathlib, sys
d = pathlib.Path(sys.argv[1])
for i in range(505):
    (d / f"20260812T000000Z-m{i:04d}.md").write_text(f"---\ntitle: m{i}\n---\nbody\n", encoding="utf-8")
PYTRUNC
trunc_dry=$(python3 "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app")
assert_contains "$trunc_dry" '"truncated": true' "Issue #21: hoard-reconcile bounds scan and reports truncated=true past 500 files"

# Fail-closed exit 2 when git or cksum is missing from PATH (using real sys.executable so shims work).
py_exec=$(python3 -c 'import sys; print(sys.executable)')
nogit_bin="$tmp/i21-nogit-bin"
mkdir -p "$nogit_bin"
cksum_path=$(command -v cksum 2>/dev/null || true)
[ -n "$cksum_path" ] && ln -s "$cksum_path" "$nogit_bin/cksum"
if PATH="$nogit_bin" "$py_exec" "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" >"$tmp/i21-nogit.out" 2>&1; then
  nogit_rc=0
else
  nogit_rc=$?
fi
assert_eq "2" "$nogit_rc" "Issue #21: squirrel.py fails closed (exit 2) when git is absent from PATH"
assert_contains "$(cat "$tmp/i21-nogit.out")" "cannot run git" "Issue #21: missing git stderr names cannot run git"

nocksum_bin="$tmp/i21-nocksum-bin"
mkdir -p "$nocksum_bin"
git_path=$(command -v git 2>/dev/null || true)
[ -n "$git_path" ] && ln -s "$git_path" "$nocksum_bin/git"
if PATH="$nocksum_bin" "$py_exec" "$runtime" hoard-reconcile --cwd "$i21_root/dir1/same-app" >"$tmp/i21-nocksum.out" 2>&1; then
  nocksum_rc=0
else
  nocksum_rc=$?
fi
assert_eq "2" "$nocksum_rc" "Issue #21: squirrel.py fails closed (exit 2) when cksum is absent from PATH"
assert_contains "$(cat "$tmp/i21-nocksum.out")" "cannot compute hoard project slug with cksum" "Issue #21: missing cksum stderr names cksum failure"
export HOME="$home"

assert_report
