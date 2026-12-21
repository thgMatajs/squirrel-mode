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

# 12. SessionStart omits (source: unknown) when absent, preserves valid source, and separates update_steps
nosrc_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-nosrc","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_not_contains "$nosrc_out" "source: unknown" "Antigravity SessionStart omits source: unknown when source is absent"
assert_contains "$nosrc_out" "Squirrel-mode session continuity. Current session checkpoint:" "Antigravity SessionStart uses clean header without source"
assert_contains "$nosrc_out" "update_steps" "Antigravity SessionStart distinguishes session-write from update_steps"

withsrc_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-src","cwd":"%s","source":"startup"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_contains "$withsrc_out" "Squirrel-mode session continuity (source: startup)." "Antigravity SessionStart preserves valid source when provided"

# 13. SessionStart fast-path sandbox status check (missing, disabled, allowed, partial, symlink)
settings_file="$home/.gemini/antigravity-cli/settings.json"
rm -f "$settings_file"
assert_contains "$nosrc_out" "Antigravity sandbox note:" "SessionStart warns when settings.json has no allowlist"
assert_contains "$nosrc_out" "--yes --allow-sandbox" "SessionStart sandbox note points to opt-in installer flag"

mkdir -p "$home/.gemini/antigravity-cli"
printf '{"enableTerminalSandbox": false}\n' >"$settings_file"
disabled_sb_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-nosb","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_not_contains "$disabled_sb_out" "Antigravity sandbox note:" "SessionStart stays quiet when enableTerminalSandbox is false"

rm -f "$settings_file"
python3 "$runtime" sandbox-allow --target antigravity >/dev/null
allowed_sb_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-oksb","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_not_contains "$allowed_sb_out" "Antigravity sandbox note:" "SessionStart stays quiet when minimal allowlist is configured"

printf '{"permissions": {"allow": ["command(git)"]}}\n' >"$settings_file"
partial_sb_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-part","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_contains "$partial_sb_out" "Antigravity sandbox note:" "SessionStart warns when allowlist is missing squirrel entries"

rm -f "$settings_file"
ln -s "$tmp/repo/file" "$settings_file"
sym_sb_out=$(printf '{"hookEventName":"SessionStart","conversationId":"conv-symsb","cwd":"%s"}' "$tmp/repo" \
  | python3 "$runtime" session-hook --format antigravity)
assert_contains "$sym_sb_out" "Antigravity sandbox note:" "SessionStart fails open with sandbox note when settings.json is symlinked"
rm -f "$settings_file"

# 14. --allow-sandbox opt-in, third-party preservation, idempotency, symlink refusal, and surgical uninstall
dry_sb_out=$(sh "$ag_install" --allow-sandbox)
assert_contains "$dry_sb_out" "Would add squirrel-mode sandbox allowlist entries" "dry-run --allow-sandbox reports planned settings update"
assert_file_absent "$settings_file" "dry-run --allow-sandbox must not create settings.json"

noflag_out=$(sh "$ag_install" --yes)
assert_file_absent "$settings_file" "install --yes without --allow-sandbox must not create settings.json"
assert_contains "$noflag_out" "--yes --allow-sandbox" "install --yes without --allow-sandbox prints opt-in guidance"

cat >"$settings_file" <<'JSON'
{
  "agentMode": "auto",
  "permissions": {
    "allow": [
      "command(git)"
    ],
    "deny": [
      "command(sudo)"
    ]
  }
}
JSON
sb_install_out=$(sh "$ag_install" --yes --allow-sandbox)
assert_contains "$sb_install_out" "Updated Antigravity sandbox allowlist" "install --yes --allow-sandbox updates settings.json"
sb_check=$(python3 - "$settings_file" "$home" <<'PY'
import json, pathlib, sys
cfg = json.loads(pathlib.Path(sys.argv[1]).read_text())
home = pathlib.Path(sys.argv[2])
assert cfg["agentMode"] == "auto", cfg
assert cfg["permissions"]["deny"] == ["command(sudo)"], cfg
allow = cfg["permissions"]["allow"]
assert "command(git)" in allow, allow
expected_script = str((home / ".agents/skills/squirrel-checkpoint/squirrel.py").resolve())
expected_ckpt = str(home / ".squirrel/checkpoints")
assert f"read_file({expected_script})" in allow, allow
assert f"write_file({expected_ckpt})" in allow, allow
assert len(allow) == 3, allow
print("ok")
PY
)
assert_eq "ok" "$sb_check" "sandbox-allow adds only the 2 minimal entries and preserves third-party rules"

sb_second_out=$(sh "$ag_install" --yes --allow-sandbox)
assert_contains "$sb_second_out" "sandbox allowlist already up to date" "second install --yes --allow-sandbox is idempotent"

sh "$ag_install" --uninstall --yes >/dev/null
sb_revoked=$(python3 - "$settings_file" <<'PY'
import json, pathlib, sys
cfg = json.loads(pathlib.Path(sys.argv[1]).read_text())
assert cfg["agentMode"] == "auto", cfg
assert cfg["permissions"]["deny"] == ["command(sudo)"], cfg
assert cfg["permissions"]["allow"] == ["command(git)"], cfg
print("ok")
PY
)
assert_eq "ok" "$sb_revoked" "uninstall revokes only squirrel-mode sandbox entries and preserves third-party rules"

rm -f "$settings_file"
ln -s "$tmp/repo/file" "$settings_file"
if sh "$ag_install" --yes --allow-sandbox >"$tmp/sb-sym.out" 2>&1; then
  sb_sym_status="unexpected-ok"
else
  sb_sym_status="refused"
fi
assert_eq "refused" "$sb_sym_status" "install --yes --allow-sandbox refuses symlinked settings.json"

sh "$ag_install" --yes >/dev/null
sb_uninst_sym=$(sh "$ag_install" --uninstall --yes)
assert_contains "$sb_uninst_sym" "Skipping $settings_file: symlink detected" "uninstall skips symlinked settings.json without blocking"
assert_not_contains "$(cat "$GEMINI_CONFIG_DIR/GEMINI.md")" "BEGIN SQUIRREL-MODE" "uninstall still removes squirrel block from GEMINI.md when settings.json is symlinked"
assert_contains "$(cat "$GEMINI_CONFIG_DIR/GEMINI.md")" "Keep this line." "uninstall preserves user GEMINI.md content when settings.json is symlinked"
rm -f "$settings_file"

# 15. squirrel-checkpoint/SKILL.md separates automatic per-session and explicit shared workflows
ckpt_skill=$(cat "$repo_root/targets/codex/skills/squirrel-checkpoint/SKILL.md")
assert_contains "$ckpt_skill" "Per-session continuity" "SKILL.md documents automatic per-session workflow"
assert_contains "$ckpt_skill" "session-show" "SKILL.md names session-show/session-write for hook workflow"
assert_contains "$ckpt_skill" "update_steps" "SKILL.md clarifies native turn checklists do not replace session checkpoints"
assert_contains "$ckpt_skill" "Shared project checkpoint" "SKILL.md keeps explicit shared-checkpoint workflow distinct"

# 16. Issue #18 CA-04: Antigravity hooks.json installs PostInvocation and migrates legacy v1 -> v2
sh "$ag_install" --yes >/dev/null
assert_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"PostInvocation"' "install wires PostInvocation hook alongside SessionStart"

# Legacy v1 (SessionStart-only) upgrades cleanly to v2 preserving third-party hooks
runtime_cmd="python3 $(python3 -c 'import pathlib,shlex,sys; print(shlex.quote(str(pathlib.Path(sys.argv[1]).resolve())))' "$runtime") session-hook --format antigravity"
python3 - "$GEMINI_CONFIG_DIR/hooks.json" "$runtime_cmd" <<'PYV1'
import json, pathlib, sys
cfg = {
    "other-plugin": {"SessionStart": [{"type": "command", "command": "echo keep"}]},
    "squirrel-mode": {"SessionStart": [{"type": "command", "command": sys.argv[2], "timeout": 5}]},
}
pathlib.Path(sys.argv[1]).write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
PYV1
python3 "$runtime" hooks-enable --target antigravity >/dev/null
v2_ok=$(python3 - "$GEMINI_CONFIG_DIR/hooks.json" "$runtime_cmd" <<'PYV2'
import json, pathlib, sys
cfg = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
assert "other-plugin" in cfg, cfg
sm = cfg["squirrel-mode"]
expected = [{"type": "command", "command": sys.argv[2], "timeout": 5}]
assert sm["SessionStart"] == expected and sm["PostInvocation"] == expected, sm
print("ok")
PYV2
)
assert_eq "ok" "$v2_ok" "hooks-enable migrates legacy v1 squirrel-mode hook to exact v2 schema and preserves third-party hooks"

# Legacy v1 can also be disabled cleanly
python3 - "$GEMINI_CONFIG_DIR/hooks.json" "$runtime_cmd" <<'PYV1B'
import json, pathlib, sys
cfg = {
    "other-plugin": {"SessionStart": [{"type": "command", "command": "echo keep"}]},
    "squirrel-mode": {"SessionStart": [{"type": "command", "command": sys.argv[2], "timeout": 5}]},
}
pathlib.Path(sys.argv[1]).write_text(json.dumps(cfg, indent=2) + "\n", encoding="utf-8")
PYV1B
python3 "$runtime" hooks-disable --target antigravity >/dev/null
assert_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"other-plugin"' "hooks-disable on v1 preserves third-party hooks"
assert_not_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"squirrel-mode"' "hooks-disable cleanly removes legacy v1 squirrel-mode hook"

# 17. Issue #18 CA-04: PostInvocation fast-path, stale detection, dedup, clean turns, and symlink refusal
tx_dir="$tmp/transcripts"
mkdir -p "$tx_dir"

# 17a. Intermediate tool round (last step is GENERIC) exits via fast-path without resolving cwd
tx_mid="$tx_dir/mid.jsonl"
cat >"$tx_mid" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"edit file"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"write_file","args":{"Path":"/tmp/a.txt"}}]}
{"step_index":2,"type":"GENERIC","content":"Created file."}
JSONL
mid_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-mid","cwd":"/nonexistent/path/fastpath","transcriptPath":"%s","invocationNum":0}' "$tx_mid" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$mid_out" "PostInvocation intermediate tool round returns {} via fast-path"

# 17b. End-of-turn read-only work returns {}
tx_ro="$tx_dir/readonly.jsonl"
cat >"$tx_ro" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"read file"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"read_file","args":{"Path":"/tmp/a.txt"}}]}
{"step_index":2,"type":"GENERIC","content":"seed"}
{"step_index":3,"type":"PLANNER_RESPONSE","content":"seed"}
JSONL
ro_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-ro","cwd":"%s","transcriptPath":"%s","invocationNum":1}' "$tmp/repo" "$tx_ro" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$ro_out" "PostInvocation stays silent on read-only turn"

# 17c. End-of-turn meaningful write without checkpoint emits strict protojson non-blocking reminder
tx_stale="$tx_dir/stale.jsonl"
cat >"$tx_stale" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"update code"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"/tmp/repo/app.py"}}]}
{"step_index":2,"type":"GENERIC","content":"Made 1 replacement"}
{"step_index":3,"type":"PLANNER_RESPONSE","content":"Done."}
JSONL
stale_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-stale","cwd":"%s","transcriptPath":"%s","invocationNum":1}' "$tmp/repo" "$tx_stale" \
  | python3 "$runtime" session-hook --format antigravity)
stale_ok=$(printf '%s' "$stale_out" | python3 -c '
import json, sys
d = json.load(sys.stdin)
assert set(d.keys()) == {"injectSteps", "terminationBehavior"}, d
assert d["terminationBehavior"] == "", d
assert len(d["injectSteps"]) == 1, d
msg = d["injectSteps"][0]["systemMessage"]["systemMessage"]
assert "checkpoint may be stale" in msg, msg
print("ok")
')
assert_eq "ok" "$stale_ok" "PostInvocation emits strict protojson reminder when meaningful work lacks checkpoint"

# 17d. Meaningful work followed by squirrel.py session-write for THIS session in same turn stays silent
printf '## Doing\nUpdated\n\n## Next\nVerify\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session conv-updated --expected missing >/dev/null
tx_updated="$tx_dir/updated.jsonl"
cat >"$tx_updated" <<JSONL
{"step_index":0,"type":"USER_INPUT","content":"update code and checkpoint"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"$tmp/repo/app.py"}}]}
{"step_index":2,"type":"GENERIC","exit_code":0,"content":"Made 1 replacement"}
{"step_index":3,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"python3 /path/squirrel.py session-write --cwd $tmp/repo --session conv-updated --expected missing"}}]}
{"step_index":4,"type":"GENERIC","exit_code":0,"content":"{}"}
{"step_index":5,"type":"PLANNER_RESPONSE","content":"Done."}
JSONL
updated_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-updated","cwd":"%s","transcriptPath":"%s","invocationNum":2}' "$tmp/repo" "$tx_updated" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$updated_out" "PostInvocation stays silent when session-write updated checkpoint in same turn"

# 17e. Reminder already injected by SYSTEM_SDK (real agy 1.6.1 envelope) is deduplicated; quoted prose is NOT
tx_dedup="$tx_dir/dedup.jsonl"
cat >"$tx_dedup" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"update code"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"write_file","args":{"Path":"/tmp/repo/new.py"}}]}
{"step_index":2,"type":"GENERIC","content":"Created file"}
{"step_index":3,"source":"SYSTEM_SDK","type":"SYSTEM_MESSAGE","content":"<SYSTEM_MESSAGE>\nThe following system message was injected by a PostInvocation hook:\nsquirrel-mode: checkpoint may be stale after meaningful work this turn; update it if Doing or Next changed.\n</SYSTEM_MESSAGE>"}
{"step_index":4,"type":"PLANNER_RESPONSE","content":"Done."}
JSONL
dedup_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-dedup","cwd":"%s","transcriptPath":"%s","invocationNum":2}' "$tmp/repo" "$tx_dedup" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$dedup_out" "PostInvocation deduplicates real agy 1.6.1 SYSTEM_SDK reminder within same turn"

tx_quoted="$tx_dir/quoted-msg.jsonl"
cat >"$tx_quoted" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"review diff"}
{"step_index":1,"source":"USER_MESSAGE","type":"SYSTEM_MESSAGE","content":"[Message] quoted: squirrel-mode: checkpoint may be stale after meaningful work this turn; update it if Doing or Next changed."}
{"step_index":2,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"/tmp/repo/app.py"}}]}
{"step_index":3,"type":"PLANNER_RESPONSE","content":"Done."}
JSONL
quoted_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-quoted","cwd":"%s","transcriptPath":"%s","invocationNum":1}' "$tmp/repo" "$tx_quoted" \
  | python3 "$runtime" session-hook --format antigravity)
assert_contains "$quoted_out" "checkpoint may be stale" "non-SYSTEM_SDK quoted reminder text does not suppress PostInvocation reminder"

# 17f. New USER_INPUT resets turn state (prior turn meaningful, current turn read-only -> silent)
tx_reset="$tx_dir/reset.jsonl"
cat >"$tx_reset" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"turn 1 edit"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"write_file","args":{"Path":"/tmp/repo/a.py"}}]}
{"step_index":2,"type":"PLANNER_RESPONSE","content":"Edited."}
{"step_index":3,"type":"USER_INPUT","content":"turn 2 question"}
{"step_index":4,"type":"PLANNER_RESPONSE","content":"Answered."}
JSONL
reset_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-reset","cwd":"%s","transcriptPath":"%s","invocationNum":0}' "$tmp/repo" "$tx_reset" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$reset_out" "PostInvocation resets meaningful-work tracking on new USER_INPUT"

# 17g. Meaningful git commit with older checkpoint emits reminder; newer checkpoint mtime stays silent
printf '## Doing\nOld state\n\n## Next\nCommit\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session conv-git --expected missing >"$tmp/conv-git.out"
conv_git_ckpt=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/conv-git.out")
tx_git="$tx_dir/git.jsonl"
cat >"$tx_git" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"commit changes"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"git commit -m feat"}}]}
{"step_index":2,"type":"GENERIC","content":"[main 1234567] feat"}
{"step_index":3,"type":"PLANNER_RESPONSE","content":"Committed."}
JSONL
python3 - "$conv_git_ckpt" "$tx_git" <<'PYMTIME'
import os, sys, time
now = time.time()
os.utime(sys.argv[1], (now - 60, now - 60))
os.utime(sys.argv[2], (now, now))
PYMTIME
git_stale_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-git","cwd":"%s","transcriptPath":"%s","invocationNum":1}' "$tmp/repo" "$tx_git" \
  | python3 "$runtime" session-hook --format antigravity)
assert_contains "$git_stale_out" "checkpoint may be stale" "PostInvocation reminds on git commit when checkpoint is older than transcript"

python3 - "$conv_git_ckpt" "$tx_git" <<'PYMTIME2'
import os, sys, time
now = time.time()
os.utime(sys.argv[2], (now - 60, now - 60))
os.utime(sys.argv[1], (now, now))
PYMTIME2
git_fresh_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-git","cwd":"%s","transcriptPath":"%s","invocationNum":1}' "$tmp/repo" "$tx_git" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$git_fresh_out" "PostInvocation stays silent when checkpoint mtime is newer than transcript"

# 17h. Symlinked or hard-linked transcript fails open silently ({})
ln -s "$tx_stale" "$tx_dir/sym-stale.jsonl"
sym_tx_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-stale","cwd":"%s","transcriptPath":"%s","invocationNum":1}' "$tmp/repo" "$tx_dir/sym-stale.jsonl" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$sym_tx_out" "PostInvocation fails open silently on symlinked transcriptPath"

cp "$tx_stale" "$tx_dir/hl-orig.jsonl"
ln "$tx_dir/hl-orig.jsonl" "$tx_dir/hl-dup.jsonl"
hl_tx_out=$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-stale","cwd":"%s","transcriptPath":"%s","invocationNum":1}' "$tmp/repo" "$tx_dir/hl-orig.jsonl" \
  | python3 "$runtime" session-hook --format antigravity)
assert_eq "{}" "$hl_tx_out" "PostInvocation fails open silently on hard-linked transcriptPath"

# 17i. J1 + S2: wrong --session, commit message mention, compound command, failed write, quoted git -C, echo rm
printf '## Doing\nOld state\n\n## Next\nContinue\n' | python3 "$runtime" session-write --cwd "$tmp/repo" --session conv-j1 --expected missing >"$tmp/conv-j1.out"
conv_j1_ckpt=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["path"])' "$tmp/conv-j1.out")
conv_j1_slug=$(basename "$(dirname "$conv_j1_ckpt")")
python3 - "$conv_j1_ckpt" <<'PYJ1T'
import os, sys, time
old = time.time() - 120
os.utime(sys.argv[1], (old, old))
PYJ1T

# Other session write must NOT silence conv-j1
tx_other="$tx_dir/other-sess.jsonl"
cat >"$tx_other" <<JSONL
{"step_index":0,"type":"USER_INPUT","content":"work"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"$tmp/repo/a.py"}}]}
{"step_index":2,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"python3 /p/squirrel.py session-write --cwd $tmp/repo --session conv-other --expected missing"}}]}
{"step_index":3,"type":"GENERIC","exit_code":0,"content":"{}"}
{"step_index":4,"type":"PLANNER_RESPONSE","content":"done"}
JSONL
assert_contains "$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-j1","cwd":"%s","transcriptPath":"%s"}' "$tmp/repo" "$tx_other" | python3 "$runtime" session-hook --format antigravity)" "checkpoint may be stale" "session-write for another session does not suppress reminder"

# Commit message mentioning 'squirrel.py session-write' must still remind
tx_cmsg="$tx_dir/cmsg.jsonl"
cat >"$tx_cmsg" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"commit"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"git commit -m \"fix squirrel.py session-write\""}}]}
{"step_index":2,"type":"GENERIC","exit_code":0,"content":"ok"}
{"step_index":3,"type":"PLANNER_RESPONSE","content":"done"}
JSONL
assert_contains "$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-j1","cwd":"%s","transcriptPath":"%s"}' "$tmp/repo" "$tx_cmsg" | python3 "$runtime" session-hook --format antigravity)" "checkpoint may be stale" "git commit mentioning squirrel.py session-write still reminds"

# Compound command: session-write && git commit must remind
tx_comp="$tx_dir/comp.jsonl"
cat >"$tx_comp" <<JSONL
{"step_index":0,"type":"USER_INPUT","content":"work"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"python3 /p/squirrel.py session-write --cwd $tmp/repo --session conv-j1 --expected x && git commit -m after"}}]}
{"step_index":2,"type":"GENERIC","exit_code":0,"content":"ok"}
{"step_index":3,"type":"PLANNER_RESPONSE","content":"done"}
JSONL
assert_contains "$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-j1","cwd":"%s","transcriptPath":"%s"}' "$tmp/repo" "$tx_comp" | python3 "$runtime" session-hook --format antigravity)" "checkpoint may be stale" "compound session-write && git commit still reminds"

# Failed session-write (exit_code 2) must still remind
tx_failw="$tx_dir/failw.jsonl"
cat >"$tx_failw" <<JSONL
{"step_index":0,"type":"USER_INPUT","content":"work"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"$tmp/repo/a.py"}}]}
{"step_index":2,"type":"GENERIC","exit_code":0,"content":"ok"}
{"step_index":3,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"python3 /p/squirrel.py session-write --cwd $tmp/repo --session conv-j1 --expected wrong"}}]}
{"step_index":4,"type":"GENERIC","exit_code":2,"content":"squirrel: malformed"}
{"step_index":5,"type":"PLANNER_RESPONSE","content":"done"}
JSONL
assert_contains "$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-j1","cwd":"%s","transcriptPath":"%s"}' "$tmp/repo" "$tx_failw" | python3 "$runtime" session-hook --format antigravity)" "checkpoint may be stale" "failed session-write (exit_code 2) still reminds"

# S2: git -C with quoted space reminds; echo with rm stays silent
tx_gitsp="$tx_dir/gitsp.jsonl"
cat >"$tx_gitsp" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"commit"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"git -C \"/tmp/my repo\" commit -m feat"}}]}
{"step_index":2,"type":"PLANNER_RESPONSE","content":"done"}
JSONL
assert_contains "$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-j1","cwd":"%s","transcriptPath":"%s"}' "$tmp/repo" "$tx_gitsp" | python3 "$runtime" session-hook --format antigravity)" "checkpoint may be stale" "git -C with quoted space path triggers reminder"

tx_echorm="$tx_dir/echorm.jsonl"
cat >"$tx_echorm" <<'JSONL'
{"step_index":0,"type":"USER_INPUT","content":"echo"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"run_command","args":{"CommandLine":"echo \"do not rm this\""}}]}
{"step_index":2,"type":"PLANNER_RESPONSE","content":"done"}
JSONL
assert_eq "{}" "$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-j1","cwd":"%s","transcriptPath":"%s"}' "$tmp/repo" "$tx_echorm" | python3 "$runtime" session-hook --format antigravity)" "echo mentioning rm does not trigger false-positive reminder"

# 17j. J6: out-of-HOME fake checkpoint path does not suppress reminder
tx_fake="$tx_dir/fake-ckpt.jsonl"
cat >"$tx_fake" <<JSONL
{"step_index":0,"type":"USER_INPUT","content":"edit"}
{"step_index":1,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"edit_file","args":{"Path":"$tmp/repo/a.py"}}]}
{"step_index":2,"type":"PLANNER_RESPONSE","tool_calls":[{"name":"write_file","args":{"Path":"/tmp/fake/.squirrel/checkpoints/codex-sessions-v1/$conv_j1_slug/conv-j1.md"}}]}
{"step_index":3,"type":"PLANNER_RESPONSE","content":"done"}
JSONL
assert_contains "$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-j1","cwd":"%s","transcriptPath":"%s"}' "$tmp/repo" "$tx_fake" | python3 "$runtime" session-hook --format antigravity)" "checkpoint may be stale" "out-of-HOME fake checkpoint path does not suppress reminder"

# 17k. J7: transcript with >64 KB trailing newlines still detects end-of-turn and reminds
tx_ws="$tx_dir/trailing-ws.jsonl"
python3 - "$tx_ws" "$tmp/repo/a.py" <<'PYWS'
import json, pathlib, sys
lines = [
    json.dumps({"step_index": 0, "type": "USER_INPUT", "content": "edit"}),
    json.dumps({"step_index": 1, "type": "PLANNER_RESPONSE", "tool_calls": [{"name": "write_file", "args": {"Path": sys.argv[2]}}]}),
    json.dumps({"step_index": 2, "type": "PLANNER_RESPONSE", "content": "done"}),
]
pathlib.Path(sys.argv[1]).write_text("\n".join(lines) + "\n" + ("\n" * 70000), encoding="utf-8")
PYWS
assert_contains "$(printf '{"hookEventName":"PostInvocation","conversationId":"conv-j1","cwd":"%s","transcriptPath":"%s"}' "$tmp/repo" "$tx_ws" | python3 "$runtime" session-hook --format antigravity)" "checkpoint may be stale" "PostInvocation handles >64 KB trailing newlines in transcript"

# 17l. S3: uninstall still removes v2 hooks.json and revokes settings.json even if installed squirrel.py was downgraded to v1
sh "$ag_install" --yes --allow-sandbox >/dev/null
python3 - "$home/.agents/skills/squirrel-checkpoint/squirrel.py" <<'PYDOWN'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
p.write_text(p.read_text(encoding="utf-8").replace("known_owned = (owned, legacy_owned_v1)", "known_owned = (legacy_owned_v1,)"), encoding="utf-8")
PYDOWN
sh "$ag_install" --uninstall --yes >/dev/null
assert_not_contains "$(cat "$GEMINI_CONFIG_DIR/hooks.json")" '"squirrel-mode"' "uninstall cleans v2 hooks.json even when installed runtime was downgraded to v1"
assert_not_contains "$(cat "$settings_file")" "squirrel-checkpoint/squirrel.py" "uninstall revokes sandbox allowlist even when installed runtime was downgraded to v1"

# 18. Issue #21: Antigravity installed runtime exposes hoard-reconcile and isolates Git discovery env.
sh "$ag_install" --yes >/dev/null
mkdir -p "$tmp/repo/subdir"
ag_dig_runtime="$home/.agents/skills/squirrel-dig/squirrel.py"
ag_rec_clean=$(python3 "$ag_dig_runtime" hoard-reconcile --cwd "$tmp/repo")
ag_rec_polluted=$(GIT_DIR="$tmp/nonexistent-other.git" GIT_WORK_TREE="$tmp/nonexistent-wt" GIT_COMMON_DIR="$tmp/nonexistent-other.git" GIT_CEILING_DIRECTORIES="$tmp/repo" GIT_OBJECT_DIRECTORY="$tmp/nonexistent-obj" python3 "$ag_dig_runtime" hoard-reconcile --cwd "$tmp/repo/subdir")
assert_contains "$ag_rec_clean" '"dry_run": true' "Issue #21: Antigravity bundled runtime supports hoard-reconcile dry-run"
assert_eq "$(printf '%s' "$ag_rec_clean" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')" "$(printf '%s' "$ag_rec_polluted" | python3 -c 'import json,sys; print(json.load(sys.stdin)["canonical"]["slug"])')" "Issue #21: Antigravity hoard-reconcile ignores ambient Git discovery env overrides"

assert_report
