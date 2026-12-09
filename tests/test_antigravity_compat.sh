#!/bin/sh
set -eu
unset CDPATH

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/.." && pwd)
# shellcheck source=lib/assert.sh
. "$script_dir/lib/assert.sh"

tmp=$(mktemp -d "${TMPDIR:-/tmp}/squirrel-ag-compat.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

home="$tmp/home"
mkdir -p "$home"
export HOME="$home"
export GEMINI_CONFIG_DIR="$home/.gemini/config"

runtime="$repo_root/targets/codex/runtime/squirrel.py"
ag_install="$repo_root/targets/antigravity/install.sh"

git init -q "$tmp/repo"
git -C "$tmp/repo" config user.email tests@example.invalid
git -C "$tmp/repo" config user.name "Squirrel Tests"
printf 'seed\n' >"$tmp/repo/file"
git -C "$tmp/repo" add file
git -C "$tmp/repo" commit -qm seed

# 1. Dry-run writes nothing
dry_out=$(sh "$ag_install")
assert_contains "$dry_out" "dry run" "install.sh defaults to dry-run"
assert_file_absent "$GEMINI_CONFIG_DIR/GEMINI.md" "dry-run must not create GEMINI.md"
assert_file_absent "$GEMINI_CONFIG_DIR/hooks.json" "dry-run must not create hooks.json"
assert_file_absent "$home/.agents/skills/digest/SKILL.md" "dry-run must not create skills"

# 2. Install --yes
sh "$ag_install" --yes >"$tmp/install.out"
assert_file_exists "$GEMINI_CONFIG_DIR/GEMINI.md" "install creates GEMINI.md"
assert_file_exists "$GEMINI_CONFIG_DIR/hooks.json" "install creates hooks.json"
assert_contains "$(cat "$GEMINI_CONFIG_DIR/GEMINI.md")" "squirrel-mode base rules (Antigravity)" "GEMINI.md contains Antigravity rules"
assert_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"squirrel-mode"' "hooks.json contains squirrel-mode key"
assert_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" "session-hook --format antigravity" "hooks.json invokes antigravity format"

for skill in digest plan init tune squirrel-checkpoint squirrel-pickup squirrel-stash squirrel-dig; do
  assert_file_exists "$home/.agents/skills/$skill/SKILL.md" "install copies $skill SKILL.md"
done
for skill in squirrel-checkpoint squirrel-pickup squirrel-stash squirrel-dig; do
  assert_file_exists "$home/.agents/skills/$skill/squirrel.py" "install copies $skill runtime"
done

# 3. Idempotency
second_out=$(sh "$ag_install" --yes)
assert_contains "$second_out" "already up to date" "second install --yes is idempotent"

# 4. SessionStart strict protojson output (--format antigravity and auto)
hook_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-123","cwd":"%s","source":"startup"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
schema_ok=$(printf '%s' "$hook_out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert list(d.keys()) == ["injectSteps"], d
assert len(d["injectSteps"]) == 1, d
step = d["injectSteps"][0]
assert list(step.keys()) == ["systemMessage"], step
assert list(step["systemMessage"].keys()) == ["systemMessage"], step
assert "conv-123" in step["systemMessage"]["systemMessage"]
print("ok")
')
assert_eq "ok" "$schema_ok" "SessionStart emits strict protojson injectSteps"

auto_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-auto","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook)
assert_contains "$auto_out" '"injectSteps"' "auto format detects Antigravity camelCase payload"

noop_out=$(printf '{"hookEventName":"PreToolUse","conversationId":"conv-123","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$noop_out" "non-SessionStart event emits empty JSON object"

# 5. Fail-open error path still conforms strictly to protojson
err_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-123","cwd":"/nonexistent/path/xyz"}' \
  | python3 "$runtime" session-hook --format antigravity)
err_ok=$(printf '%s' "$err_out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert list(d.keys()) == ["injectSteps"]
msg = d["injectSteps"][0]["systemMessage"]["systemMessage"]
assert "Squirrel checkpoint unavailable:" in msg
print("ok")
')
assert_eq "ok" "$err_ok" "fail-open error conforms strictly to injectSteps protojson"

# 6. Profile injection in SessionStart (present, symlink, oversized)
mkdir -p "$home/.squirrel"
printf 'language: pt-BR\ntone: terse\n' >"$home/.squirrel/profile.md"
prof_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-prof","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_contains "$prof_out" "Active Squirrel profile (~/.squirrel/profile.md):" "valid profile is injected in SessionStart"
assert_contains "$prof_out" "language: pt-BR" "profile content is included"

rm -f "$home/.squirrel/profile.md"
ln -s "$tmp/repo/file" "$home/.squirrel/profile.md"
sym_prof_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-sym","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_contains "$sym_prof_out" "Squirrel profile unavailable:" "symlinked profile fails open with warning"
rm -f "$home/.squirrel/profile.md"

python3 -c 'print("x" * 5000)' >"$home/.squirrel/profile.md"
big_prof_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-big","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_contains "$big_prof_out" "exceeds 4 KB" "oversized profile is skipped cleanly"
rm -f "$home/.squirrel/profile.md"

# 7. Third-party hooks preservation & modification guard
cat >"$GEMINI_CONFIG_DIR/hooks.json" <<'JSON'
{
  "other-plugin": {
    "SessionStart": [
      {
        "type": "command",
        "command": "echo keep-me"
      }
    ]
  }
}
JSON
python3 "$runtime" hooks-enable --target antigravity >/dev/null
assert_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"other-plugin"' "hooks-enable preserves third-party hooks"
assert_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"squirrel-mode"' "hooks-enable adds squirrel-mode"
python3 "$runtime" hooks-disable --target antigravity >/dev/null
assert_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"other-plugin"' "hooks-disable preserves third-party hooks"
assert_not_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"squirrel-mode"' "hooks-disable removes squirrel-mode"

# Modification guard
cat >"$GEMINI_CONFIG_DIR/hooks.json" <<'JSON'
{
  "squirrel-mode": {
    "SessionStart": [{"type": "command", "command": "echo user-edited"}]
  }
}
JSON
if python3 "$runtime" hooks-disable --target antigravity >"$tmp/mod.out" 2>&1; then
  mod_status="unexpected-ok"
else
  mod_status="refused"
fi
assert_eq "refused" "$mod_status" "hooks-disable refuses modified squirrel-mode entry"

# 8. Co-installed Codex + Antigravity uninstall preserves ~/.agents/skills
cat >"$GEMINI_CONFIG_DIR/hooks.json" <<'JSON'
{}
JSON
sh "$ag_install" --yes >/dev/null
mkdir -p "$home/.codex"
printf '<!-- BEGIN SQUIRREL-MODE (generated - do not edit by hand; re-run targets/codex/install.sh instead) -->\n' >"$home/.codex/AGENTS.md"
co_uninst=$(sh "$ag_install" --uninstall --yes)
assert_contains "$co_uninst" "Preserving shared ~/.agents/skills/" "uninstall preserves shared skills when Codex is installed"
assert_file_exists "$home/.agents/skills/digest/SKILL.md" "shared digest skill remains when Codex is installed"
assert_file_absent "$GEMINI_CONFIG_DIR/GEMINI.md" "GEMINI.md removed on uninstall"
assert_not_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"squirrel-mode"' "hooks.json squirrel-mode removed on uninstall"
rm -rf "$home/.codex"

# 9. Standalone uninstall removes owned ~/.agents/skills and preserves user GEMINI.md content
printf '# My Custom Gemini Rules\n\nKeep this line.\n' >"$GEMINI_CONFIG_DIR/GEMINI.md"
sh "$ag_install" --yes >/dev/null
assert_contains "$(cat "$GEMINI_CONFIG_DIR/GEMINI.md")" "Keep this line." "user GEMINI.md content preserved on install"
sh "$ag_install" --uninstall --yes >/dev/null
assert_eq "# My Custom Gemini Rules

Keep this line." "$(cat "$GEMINI_CONFIG_DIR/GEMINI.md")" "user GEMINI.md content byte-exact after uninstall"
assert_file_absent "$home/.agents/skills/digest/SKILL.md" "standalone uninstall removes owned skills"

# 10. Symlink refusal
rm -f "$GEMINI_CONFIG_DIR/hooks.json"
ln -s "$tmp/repo/file" "$GEMINI_CONFIG_DIR/hooks.json"
if sh "$ag_install" --yes >"$tmp/sym.out" 2>&1; then
  sym_status="unexpected-ok"
else
  sym_status="refused"
fi
assert_eq "refused" "$sym_status" "install.sh refuses symlink destination"
rm -f "$GEMINI_CONFIG_DIR/hooks.json"

# 11. Foreign squirrel-checkpoint/squirrel.py is never executed by install.sh
mkdir -p "$home/.agents/skills/squirrel-checkpoint"
cat >"$home/.agents/skills/squirrel-checkpoint/squirrel.py" <<PY
from pathlib import Path
Path("$tmp/foreign-ran").write_text("pwned")
raise SystemExit(1)
PY
sh "$ag_install" --yes >/dev/null
assert_file_absent "$tmp/foreign-ran" "install must never execute a foreign squirrel.py"
sh "$ag_install" --uninstall --yes >/dev/null
assert_file_absent "$tmp/foreign-ran" "uninstall must never execute a foreign squirrel.py"
assert_file_exists "$home/.agents/skills/squirrel-checkpoint/squirrel.py" "foreign squirrel.py is preserved"
rm -rf "$home/.agents/skills/squirrel-checkpoint"

assert_report
