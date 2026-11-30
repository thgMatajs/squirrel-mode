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
  assert_file_exists "$home/.agents/skills/$skill/squirrel.py" "installer bundles runtime in $skill"
  assert_contains "$(cat "$home/.agents/skills/$skill/squirrel.py")" "GENERATED FILE" "runtime has ownership banner"
done
assert_file_exists "$home/.agents/skills/digest/SKILL.md" "existing digest skill remains installed"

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
last_used: 20261130T000000Z
uses: 0
status: active
superseded_by:
title: project test memory
---
Current repository convention.
EOF
results=$(python3 "$runtime" search --scope both --cwd "$tmp/repo/subdir" --query test --limit 5)
assert_contains "$results" "global test memory" "search includes existing global Claude memory"
assert_contains "$results" "project test memory" "search includes legacy project memory from repository root"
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
assert_contains "$(cat "$home/.squirrel/hoard/projects/$legacy_slug/20261130T000000Z-project-test.md")" "uses: 1" "selected read increments uses"

mkdir -p "$home/.agents/skills/squirrel-dig"
printf 'foreign\n' >"$home/.agents/skills/squirrel-dig/foreign.txt"
sh "$repo_root/targets/codex/install.sh" --uninstall --yes >"$tmp/uninstall.out"
assert_file_exists "$home/.agents/skills/squirrel-dig/foreign.txt" "uninstall preserves foreign skill files"
assert_file_exists "$home/.squirrel/hoard/global/20261130T000000Z-global-test.md" "uninstall preserves hoard data"
[ ! -e "$home/.agents/skills/squirrel-checkpoint/SKILL.md" ] && no_skill=removed || no_skill=present
assert_eq removed "$no_skill" "uninstall removes owned Codex skills"
[ ! -e "$home/.agents/skills/squirrel-checkpoint/squirrel.py" ] && no_runtime=removed || no_runtime=present
assert_eq removed "$no_runtime" "uninstall removes owned runtime"

assert_report
