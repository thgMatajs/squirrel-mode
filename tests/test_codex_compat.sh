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
import pathlib, subprocess, re, sys
root=pathlib.Path(sys.argv[1]).resolve()
raw=subprocess.run(['git','-C',str(root),'rev-parse','--git-common-dir'],check=True,text=True,stdout=subprocess.PIPE).stdout.strip()
common=pathlib.Path(raw); common=common if common.is_absolute() else root/common
resolved=common.resolve().parent if common.resolve().name == '.git' else common.resolve()
print(re.sub(r'[^A-Za-z0-9._-]', '-', resolved.name)+'-'+subprocess.run(['cksum'],input=str(resolved).encode(),check=True,stdout=subprocess.PIPE).stdout.decode().split()[0])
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

# CA-03: malformed session-write emits actionable 4-line format skeleton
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

# CA-02: safe non-destructive session-archive (dry-run read-only, --yes moves expired only, collision disambiguation, fail-closed on invalid max-age & symlinks)
arch_home="$tmp/archive-home"
mkdir -p "$arch_home"
export HOME="$arch_home"

# Dry-run on fresh repo with no checkpoints creates nothing under ~/.squirrel/checkpoints/
dry_empty=$(python3 "$runtime" session-archive --cwd "$tmp/repo")
assert_contains "$dry_empty" '"dry_run": true' "session-archive defaults to dry-run"
assert_contains "$dry_empty" '"archived": []' "session-archive dry-run reports empty list on fresh repo"
assert_file_absent "$arch_home/.squirrel/checkpoints/codex-sessions-v1" "session-archive dry-run is read-only and creates no directories"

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
export HOME="$home"

assert_report
