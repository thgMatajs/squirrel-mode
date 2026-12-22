#!/bin/sh
# install.sh - installs squirrel-mode's Antigravity CLI artifacts into the
# user's home directory. The only files it creates or modifies are under
# $HOME (or $GEMINI_CONFIG_DIR when set). It never writes inside any
# project repository:
#
#   1. ~/.gemini/config/GEMINI.md (or $GEMINI_CONFIG_DIR/GEMINI.md) - a
#      delimited block (BEGIN/END markers below) is appended or replaced
#      in place, preserving all user content outside the block byte-for-byte.
#      Marker detection is fence-aware (ignores ``` and ~~~ fences) and
#      verifies ownership via the exact GENERATED FILE banner line.
#   2. ~/.agents/skills/<name>/SKILL.md + squirrel.py runtime - copied from
#      targets/codex/skills/ and targets/codex/runtime/squirrel.py, using
#      exact full-line GENERATED FILE banner ownership checks.
#      On --uninstall, shared ~/.agents/skills/ entries are preserved if
#      ~/.codex/AGENTS.md still has an active Codex squirrel-mode block.
#   3. ~/.gemini/config/hooks.json (or $GEMINI_CONFIG_DIR/hooks.json) -
#      manages only the top-level "squirrel-mode" SessionStart and
#      PostInvocation hooks via squirrel.py hooks-enable/hooks-disable
#      --target antigravity.
#   4. ~/.gemini/config/.squirrel-install.lock - mkdir-based mutex held
#      only during real writes (--yes).
#
# Dry-run by default: pass --yes to write, --uninstall to remove.
# Refuses symlinks at any owned destination path with zero writes.
# POSIX sh, no network calls, shellcheck-clean.
set -eu

unset CDPATH

script_dir=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$script_dir/../.." && pwd)

BEGIN_MARKER="<!-- BEGIN SQUIRREL-MODE (generated - do not edit by hand; re-run targets/antigravity/install.sh instead) -->"
END_MARKER="<!-- END SQUIRREL-MODE -->"
CODEX_BEGIN_MARKER="<!-- BEGIN SQUIRREL-MODE (generated - do not edit by hand; re-run targets/codex/install.sh instead) -->"
GENERATED_TAG="<!-- GENERATED FILE. Source:"

bundled_gemini="$repo_root/targets/antigravity/GEMINI.md"
bundled_runtime="$repo_root/targets/codex/runtime/squirrel.py"

fail() {
  echo "install.sh: ERROR: $1" >&2
  exit 1
}

usage() {
  cat <<'USAGE'
Usage: targets/antigravity/install.sh [--yes] [--allow-sandbox] [--uninstall] [--help]

Installs squirrel-mode's Antigravity CLI artifacts:
  - a delimited block inside ~/.gemini/config/GEMINI.md (or $GEMINI_CONFIG_DIR/GEMINI.md)
  - eight skills, copied to ~/.agents/skills/<name>/SKILL.md
  - the bundled Python 3 runtime for state skills and lifecycle hooks
  - the "squirrel-mode" SessionStart and PostInvocation entries in ~/.gemini/config/hooks.json
  - optional (--allow-sandbox): minimal read_file/write_file allowlist entries in
    ~/.gemini/antigravity-cli/settings.json (or $ANTIGRAVITY_CLI_SETTINGS)

Options:
  --yes            Actually write/remove files (default is dry-run)
  --allow-sandbox  Opt in to adding minimal sandbox permissions.allow rules to settings.json
  --uninstall      Remove installed squirrel-mode Antigravity artifacts
  --help           Show this help text

Concurrency: real writes (--yes) acquire .squirrel-install.lock inside
the Antigravity config directory.
USAGE
}

action="install"
do_write="no"
allow_sandbox="no"

for arg in "$@"; do
  case "$arg" in
    --yes) do_write="yes" ;;
    --allow-sandbox) allow_sandbox="yes" ;;
    --uninstall) action="uninstall" ;;
    --help|-h)
      usage
      exit 0
      ;;
    *) fail "unknown argument: $arg (run with --help for usage)" ;;
  esac
done

[ -n "${HOME:-}" ] || fail "HOME is not set"

if [ -n "${GEMINI_CONFIG_DIR:-}" ]; then
  gemini_config_dir=$GEMINI_CONFIG_DIR
else
  gemini_config_dir="$HOME/.gemini/config"
fi

gemini_file="$gemini_config_dir/GEMINI.md"
hooks_file="$gemini_config_dir/hooks.json"
agents_home="$HOME/.agents"
agents_skills_dir="$agents_home/skills"

if [ -n "${ANTIGRAVITY_CLI_SETTINGS:-}" ]; then
  antigravity_settings_file=$ANTIGRAVITY_CLI_SETTINGS
  antigravity_cli_dir=$(dirname "$antigravity_settings_file")
else
  antigravity_cli_dir="$HOME/.gemini/antigravity-cli"
  antigravity_settings_file="$antigravity_cli_dir/settings.json"
fi

if [ -n "${CODEX_HOME:-}" ]; then
  codex_agents_file="$CODEX_HOME/AGENTS.md"
else
  codex_agents_file="$HOME/.codex/AGENTS.md"
fi

fail_if_symlink() {
  path=$1
  desc=$2
  if [ -L "$path" ]; then
    fail "$desc ($path) is a symlink - refusing to overwrite or sever a symlink."
  fi
}

validate_destination() {
  path=$1
  desc=$2
  fail_if_symlink "$path" "$desc"
  if [ -e "$path" ] && [ ! -f "$path" ]; then
    fail "$desc ($path) exists but is not a regular file - refusing to touch it."
  fi
}

if [ -z "${GEMINI_CONFIG_DIR:-}" ]; then
  fail_if_symlink "$HOME/.gemini" "\$HOME/.gemini"
fi
fail_if_symlink "$gemini_config_dir" "Antigravity config directory"
validate_destination "$gemini_file" "GEMINI.md"
validate_destination "$hooks_file" "hooks.json"
if [ "$allow_sandbox" = "yes" ]; then
  if [ -z "${ANTIGRAVITY_CLI_SETTINGS:-}" ]; then
    fail_if_symlink "$HOME/.gemini" "\$HOME/.gemini"
  fi
  fail_if_symlink "$antigravity_cli_dir" "Antigravity CLI settings directory"
  validate_destination "$antigravity_settings_file" "Antigravity CLI settings.json"
fi

for cmd_name in digest plan init tune squirrel-checkpoint squirrel-pickup squirrel-stash squirrel-dig; do
  validate_destination "$agents_skills_dir/$cmd_name/SKILL.md" "\$HOME/.agents/skills/$cmd_name/SKILL.md"
done
for cmd_name in squirrel-checkpoint squirrel-pickup squirrel-stash squirrel-dig; do
  validate_destination "$agents_skills_dir/$cmd_name/squirrel.py" "\$HOME/.agents/skills/$cmd_name/squirrel.py"
done

if [ -f "$gemini_file" ] && [ ! -r "$gemini_file" ]; then
  fail "$gemini_file exists but is not readable (permission denied)."
fi

ensure_trailing_newline() {
  f=$1
  [ -s "$f" ] || return 0
  last_byte=$(tail -c 1 "$f" | od -An -tu1 | tr -d ' \n')
  if [ "$last_byte" != "10" ]; then
    printf '\n' >>"$f"
  fi
}

print_first_n_lines() {
  f=$1
  n=$2
  [ "$n" -gt 0 ] || return 0
  head -n "$n" "$f"
}

marker_scan() {
  file=$1
  awk -v b="$BEGIN_MARKER" -v e="$END_MARKER" '
    function fence_run(s, ch,    i, n) {
      n = 0
      for (i = 1; i <= length(s); i++) {
        if (substr(s, i, 1) == ch) { n++ } else { break }
      }
      return n
    }
    {
      line = $0
      trimmed = line
      sub(/^ {0,3}/, "", trimmed)
      if (in_fence) {
        if (line == b || line == e) { fenced_hits++ }
        first = substr(trimmed, 1, 1)
        if (first == fence_char) {
          clen = fence_run(trimmed, fence_char)
          rest = substr(trimmed, clen + 1)
          gsub(/[ \t]/, "", rest)
          if (clen >= fence_open_len && rest == "") {
            in_fence = 0
          }
        }
        next
      }
      first = substr(trimmed, 1, 1)
      if (first == "`" || first == "~") {
        olen = fence_run(trimmed, first)
        if (olen >= 3) {
          in_fence = 1
          fence_char = first
          fence_open_len = olen
          next
        }
      }
      if (line == b && !begin_count) { begin_line = NR }
      if (line == b) { begin_count++ }
      if (line == e && !end_count) { end_line = NR }
      if (line == e) { end_count++ }
    }
    END { printf "%d %d %d %d %d %d\n", begin_line, end_line, begin_count, end_count, in_fence, fenced_hits }
  ' "$file"
}

find_marker_lines() {
  # shellcheck disable=SC2046
  set -- $(marker_scan "$1")
  printf '%s %s\n' "$1" "$2"
}

file_ends_inside_open_fence() {
  [ -f "$1" ] || { printf 'no\n'; return 0; }
  # shellcheck disable=SC2046
  set -- $(marker_scan "$1")
  if [ "$5" = "1" ]; then
    printf 'yes\n'
  else
    printf 'no\n'
  fi
}

markers_state() {
  [ -f "$1" ] || { printf 'none\n'; return 0; }
  # shellcheck disable=SC2046
  set -- $(marker_scan "$1")
  b=$1; e=$2; bc=$3; ec=$4
  if [ "$b" -eq 0 ] && [ "$e" -eq 0 ]; then
    printf 'none\n'
    return 0
  fi
  if [ "$b" -gt 0 ] && [ "$e" -gt "$b" ] && [ "$bc" -eq 1 ] && [ "$ec" -eq 1 ]; then
    printf 'ok\n'
  else
    printf 'corrupt\n'
  fi
}

banner_line_for() {
  source_path=$1
  line=$(grep -m1 -F "$GENERATED_TAG" "$source_path" 2>/dev/null || true)
  [ -n "$line" ] || fail "could not find a '$GENERATED_TAG' banner line inside $source_path; run 'sh scripts/build.sh' first."
  printf '%s\n' "$line"
}

classify_dedicated_file() {
  path=$1
  expected=$2
  [ -f "$path" ] || { printf 'absent\n'; return 0; }
  if grep -qFx -- "$expected" "$path" 2>/dev/null; then
    printf 'ours\n'
  else
    printf 'foreign\n'
  fi
}

require_bundled_gemini() {
  [ -f "$bundled_gemini" ] || fail "bundled Antigravity rules file not found at $bundled_gemini"
  state=$(markers_state "$bundled_gemini")
  [ "$state" = "none" ] || fail "bundled $bundled_gemini must not contain squirrel-mode markers"
}

require_own_gemini_block() {
  blk_b=$1
  blk_e=$2
  blk_gerund=$3
  require_bundled_gemini
  blk_expected=$(banner_line_for "$bundled_gemini")
  if sed -n "${blk_b},${blk_e}p" "$gemini_file" | grep -qFx -- "$blk_expected"; then
    return 0
  fi
  fail "$gemini_file has squirrel-mode markers, but the content between them does not match our generated banner; refusing before $blk_gerund."
}

write_destination() {
  destination=$1
  content_file=$2
  if [ -e "$destination" ] && [ ! -w "$destination" ]; then
    fail "$destination is not writable (permission denied)."
  fi
  dest_dir=$(dirname "$destination")
  base=$(basename "$destination")
  temp="$dest_dir/.$base.tmp.$$"
  current_staging_path="$temp"
  if [ -f "$destination" ]; then
    cp "$destination" "$temp"
    cat "$content_file" >"$temp"
  else
    : >"$temp"
    chmod go-w "$temp"
    cat "$content_file" >"$temp"
  fi
  mv "$temp" "$destination"
  current_staging_path=""
}

render_gemini_install() {
  out=$1
  require_bundled_gemini
  if [ ! -f "$gemini_file" ]; then
    {
      printf '%s\n' "$BEGIN_MARKER"
      cat "$bundled_gemini"
      ensure_trailing_newline "$bundled_gemini"
      printf '%s\n' "$END_MARKER"
    } >"$out"
    return 0
  fi

  state=$(markers_state "$gemini_file")
  case "$state" in
    corrupt)
      fail "$gemini_file has corrupt or unpaired squirrel-mode markers; fix by hand before re-running."
      ;;
    none)
      if [ "$(file_ends_inside_open_fence "$gemini_file")" = "yes" ]; then
        fail "$gemini_file ends inside an unterminated code fence; close the fence before re-running."
      fi
      cp "$gemini_file" "$out"
      ensure_trailing_newline "$out"
      if [ -s "$out" ]; then
        printf '\n' >>"$out"
      fi
      {
        printf '%s\n' "$BEGIN_MARKER"
        cat "$bundled_gemini"
        ensure_trailing_newline "$bundled_gemini"
        printf '%s\n' "$END_MARKER"
      } >>"$out"
      ;;
    ok)
      # shellcheck disable=SC2046
      set -- $(find_marker_lines "$gemini_file")
      b=$1; e=$2
      require_own_gemini_block "$b" "$e" "replacing"
      before_n=$((b - 1))
      after_start=$((e + 1))
      {
        print_first_n_lines "$gemini_file" "$before_n"
        printf '%s\n' "$BEGIN_MARKER"
        cat "$bundled_gemini"
        ensure_trailing_newline "$bundled_gemini"
        printf '%s\n' "$END_MARKER"
        tail -n "+$after_start" "$gemini_file"
      } >"$out"
      ;;
  esac
}

render_gemini_uninstall() {
  out=$1
  [ -f "$gemini_file" ] || return 0
  state=$(markers_state "$gemini_file")
  case "$state" in
    corrupt)
      fail "$gemini_file has corrupt or unpaired squirrel-mode markers; fix by hand before uninstalling."
      ;;
    none)
      cp "$gemini_file" "$out"
      return 0
      ;;
    ok)
      # shellcheck disable=SC2046
      set -- $(find_marker_lines "$gemini_file")
      b=$1; e=$2
      require_own_gemini_block "$b" "$e" "removing"
      before_n=$((b - 1))
      after_start=$((e + 1))
      {
        print_first_n_lines "$gemini_file" "$before_n"
        tail -n "+$after_start" "$gemini_file"
      } >"$out"
      ;;
  esac
}

work_tmp=$(mktemp -d "${TMPDIR:-/tmp}/squirrel-ag-install.XXXXXX")
lock_dir=""
current_staging_path=""

cleanup_all() {
  if [ -n "$current_staging_path" ] && [ -e "$current_staging_path" ]; then
    rm -f "$current_staging_path"
  fi
  if [ -n "$lock_dir" ] && [ -d "$lock_dir" ]; then
    rmdir "$lock_dir" 2>/dev/null || true
  fi
  rm -rf "$work_tmp"
}

trap cleanup_all EXIT
trap 'cleanup_all; exit 129' HUP
trap 'cleanup_all; exit 130' INT
trap 'cleanup_all; exit 143' TERM

if [ "$do_write" = "yes" ]; then
  if [ "$action" = "install" ]; then
    mkdir -p "$gemini_config_dir"
  fi
  if [ -d "$gemini_config_dir" ]; then
    lock_dir="$gemini_config_dir/.squirrel-install.lock"
    if ! mkdir "$lock_dir" 2>/dev/null; then
      lock_dir=""
      fail "another squirrel-mode install/uninstall is already running ($gemini_config_dir/.squirrel-install.lock exists)."
    fi
  fi
fi

# 1. Manage GEMINI.md
if [ "$action" = "install" ]; then
  rendered="$work_tmp/GEMINI.md"
  render_gemini_install "$rendered"
  if [ -f "$gemini_file" ] && cmp -s "$rendered" "$gemini_file"; then
    echo "$gemini_file already up to date - nothing to do."
  else
    if [ -f "$gemini_file" ]; then
      echo "Would update $gemini_file"
    else
      echo "Would create $gemini_file"
    fi
    if [ "$do_write" = "yes" ]; then
      write_destination "$gemini_file" "$rendered"
      echo "Updated: $gemini_file"
    fi
  fi
else
  if [ -f "$gemini_file" ]; then
    rendered="$work_tmp/GEMINI.md"
    render_gemini_uninstall "$rendered"
    if cmp -s "$rendered" "$gemini_file"; then
      echo "$gemini_file has no squirrel-mode block - nothing to do."
    elif [ ! -s "$rendered" ]; then
      echo "Would remove empty $gemini_file"
      if [ "$do_write" = "yes" ]; then
        rm -f "$gemini_file"
        echo "Uninstalled: removed $gemini_file"
      fi
    else
      echo "Would remove squirrel-mode block from $gemini_file"
      if [ "$do_write" = "yes" ]; then
        write_destination "$gemini_file" "$rendered"
        echo "Uninstalled: updated $gemini_file"
      fi
    fi
  else
    echo "$gemini_file does not exist - nothing to uninstall there."
  fi
fi

# 2. Check Codex co-installation before touching shared ~/.agents/skills/ on uninstall
codex_coinstalled="no"
if [ "$action" = "uninstall" ] && [ -f "$codex_agents_file" ]; then
  if grep -qFx -- "$CODEX_BEGIN_MARKER" "$codex_agents_file" 2>/dev/null; then
    codex_coinstalled="yes"
  fi
fi

trusted_runtime_path() {
  candidate="$agents_skills_dir/squirrel-checkpoint/squirrel.py"
  if [ -f "$candidate" ] && [ "$(classify_dedicated_file "$candidate" "$(banner_line_for "$bundled_runtime")")" = "ours" ]; then
    printf '%s\n' "$candidate"
  elif [ -f "$bundled_runtime" ]; then
    printf '%s\n' "$bundled_runtime"
  fi
}

# 3. Disable Antigravity hooks and revoke squirrel-mode sandbox allowlist before removing runtime on uninstall
if [ "$action" = "uninstall" ]; then
  if [ -f "$bundled_runtime" ]; then
    hook_runtime="$bundled_runtime"
  else
    hook_runtime=$(trusted_runtime_path)
  fi
  installed_runtime_target="$agents_skills_dir/squirrel-checkpoint/squirrel.py"
  if [ "$(classify_dedicated_file "$installed_runtime_target" "$(banner_line_for "$bundled_runtime")")" = "foreign" ]; then
    hook_target_path="$bundled_runtime"
  else
    hook_target_path="$installed_runtime_target"
  fi
  if [ -f "$hooks_file" ] && [ -n "$hook_runtime" ]; then
    echo "Would disable the squirrel-mode Antigravity lifecycle hooks in $hooks_file."
    if [ "$do_write" = "yes" ]; then
      GEMINI_CONFIG_DIR="$gemini_config_dir" python3 "$hook_runtime" hooks-disable --target antigravity --runtime-path "$hook_target_path" >/dev/null \
        || fail "Could not safely disable the Antigravity lifecycle hooks."
      echo "Disabled Antigravity lifecycle hooks in $hooks_file."
    fi
  fi
  if [ -n "$hook_runtime" ]; then
    if [ -L "$antigravity_cli_dir" ] || [ -L "$antigravity_settings_file" ]; then
      echo "Skipping $antigravity_settings_file: symlink detected; review sandbox rules manually."
    elif [ -f "$antigravity_settings_file" ]; then
      echo "Would revoke any squirrel-mode sandbox allowlist entries from $antigravity_settings_file."
      if [ "$do_write" = "yes" ]; then
        revoke_out=$(ANTIGRAVITY_CLI_SETTINGS="$antigravity_settings_file" python3 "$hook_runtime" sandbox-revoke --target antigravity --runtime-path "$hook_target_path") \
          || fail "Could not safely revoke squirrel-mode sandbox entries from $antigravity_settings_file."
        case "$revoke_out" in
          *'"changed": true'*)
            echo "Revoked squirrel-mode sandbox allowlist entries from $antigravity_settings_file."
            ;;
        esac
      fi
    fi
  fi
fi

# 4. Manage ~/.agents/skills/* and squirrel.py runtime
pair_status() {
  name=$1
  s_src="$repo_root/targets/codex/skills/$name/SKILL.md"
  s_dst="$agents_skills_dir/$name/SKILL.md"
  r_dst="$agents_skills_dir/$name/squirrel.py"
  s_kind=$(classify_dedicated_file "$s_dst" "$(banner_line_for "$s_src")")
  r_kind=$(classify_dedicated_file "$r_dst" "$(banner_line_for "$bundled_runtime")")
  if [ "$s_kind" = "foreign" ] || [ "$r_kind" = "foreign" ]; then
    printf 'foreign\n'
  else
    printf 'ok\n'
  fi
}

pair_checkpoint=$(pair_status squirrel-checkpoint)
pair_pickup=$(pair_status squirrel-pickup)
pair_stash=$(pair_status squirrel-stash)
pair_dig=$(pair_status squirrel-dig)

removed_own_skill="no"
if [ "$action" = "uninstall" ] && [ "$codex_coinstalled" = "yes" ]; then
  echo "Preserving shared ~/.agents/skills/ entries because Codex squirrel-mode is still installed."
else
  # opencode-enable may have written a block naming the installed runtime;
  # leaving it would point OpenCode at a deleted script.
  opencode_agents="${XDG_CONFIG_HOME:-$HOME/.config}/opencode/AGENTS.md"
  if [ "$action" = "uninstall" ] && [ -f "$opencode_agents" ] \
    && grep -Eq '\.agents/skills/squirrel-[a-z]+/squirrel\.py.? global-rules --help' "$opencode_agents" 2>/dev/null; then
    echo "Would remove the squirrel-mode global-rules integration from OpenCode, because $opencode_agents points at the runtime being removed."
    if [ "$do_write" = "yes" ]; then
      opencode_out=$(python3 "$repo_root/targets/codex/runtime/squirrel.py" opencode-disable --yes) \
        || fail "Could not safely remove the OpenCode integration; installed runtime was retained. Delete the SQUIRREL-GLOBAL-RULES block from $opencode_agents by hand and re-run. Details: $opencode_out"
      echo "Removed the squirrel-mode global-rules integration from OpenCode."
    fi
  fi
  for cmd_name in digest plan init tune squirrel-checkpoint squirrel-pickup squirrel-stash squirrel-dig; do
    case "$cmd_name" in
      squirrel-checkpoint) [ "$pair_checkpoint" = "foreign" ] && { echo "Skipping $cmd_name: foreign skill/runtime file present."; continue; } ;;
      squirrel-pickup) [ "$pair_pickup" = "foreign" ] && { echo "Skipping $cmd_name: foreign skill/runtime file present."; continue; } ;;
      squirrel-stash) [ "$pair_stash" = "foreign" ] && { echo "Skipping $cmd_name: foreign skill/runtime file present."; continue; } ;;
      squirrel-dig) [ "$pair_dig" = "foreign" ] && { echo "Skipping $cmd_name: foreign skill/runtime file present."; continue; } ;;
    esac
    src="$repo_root/targets/codex/skills/$cmd_name/SKILL.md"
    dest="$agents_skills_dir/$cmd_name/SKILL.md"
    validate_destination "$dest" "\$HOME/.agents/skills/$cmd_name/SKILL.md"
    kind=$(classify_dedicated_file "$dest" "$(banner_line_for "$src")")
    if [ "$action" = "install" ]; then
      case "$kind" in
        foreign) echo "Skipping $dest: foreign file exists." ;;
        absent)
          echo "Would create $dest"
          if [ "$do_write" = "yes" ]; then
            mkdir -p "$agents_skills_dir/$cmd_name"
            write_destination "$dest" "$src"
            echo "Installed: $dest"
          fi
          ;;
        ours)
          if cmp -s "$src" "$dest"; then
            echo "$dest already up to date - nothing to do."
          else
            echo "Would update $dest"
            if [ "$do_write" = "yes" ]; then
              write_destination "$dest" "$src"
              echo "Updated: $dest"
            fi
          fi
          ;;
      esac
    else
      case "$kind" in
        ours)
          echo "Would remove $dest"
          if [ "$do_write" = "yes" ]; then
            rm -f "$dest"
            removed_own_skill="yes"
            echo "Uninstalled: removed $dest"
          fi
          ;;
        foreign) echo "Not removing $dest: it is not a squirrel-mode file." ;;
        absent) echo "$dest does not exist - nothing to uninstall there." ;;
      esac
    fi
  done

  for cmd_name in squirrel-checkpoint squirrel-pickup squirrel-stash squirrel-dig; do
    case "$cmd_name" in
      squirrel-checkpoint) [ "$pair_checkpoint" = "foreign" ] && continue ;;
      squirrel-pickup) [ "$pair_pickup" = "foreign" ] && continue ;;
      squirrel-stash) [ "$pair_stash" = "foreign" ] && continue ;;
      squirrel-dig) [ "$pair_dig" = "foreign" ] && continue ;;
    esac
    dest="$agents_skills_dir/$cmd_name/squirrel.py"
    validate_destination "$dest" "\$HOME/.agents/skills/$cmd_name/squirrel.py"
    kind=$(classify_dedicated_file "$dest" "$(banner_line_for "$bundled_runtime")")
    if [ "$action" = "install" ]; then
      case "$kind" in
        foreign) echo "Skipping $dest: foreign file exists." ;;
        absent)
          echo "Would create $dest"
          if [ "$do_write" = "yes" ]; then
            mkdir -p "$agents_skills_dir/$cmd_name"
            write_destination "$dest" "$bundled_runtime"
            echo "Installed: $dest"
          fi
          ;;
        ours)
          if cmp -s "$bundled_runtime" "$dest"; then
            echo "$dest already up to date - nothing to do."
          else
            echo "Would update $dest"
            if [ "$do_write" = "yes" ]; then
              write_destination "$dest" "$bundled_runtime"
              echo "Updated: $dest"
            fi
          fi
          ;;
      esac
    else
      case "$kind" in
        ours)
          echo "Would remove $dest"
          if [ "$do_write" = "yes" ]; then
            rm -f "$dest"
            removed_own_skill="yes"
            echo "Uninstalled: removed $dest"
          fi
          ;;
        foreign) echo "Not removing $dest: it is not a squirrel-mode runtime." ;;
        absent) echo "$dest does not exist - nothing to uninstall there." ;;
      esac
    fi
  done

  if [ "$action" = "uninstall" ] && [ "$do_write" = "yes" ] && [ "$removed_own_skill" = "yes" ]; then
    for cmd_name in digest plan init tune squirrel-checkpoint squirrel-pickup squirrel-stash squirrel-dig; do
      rmdir "$agents_skills_dir/$cmd_name" 2>/dev/null || true
    done
    rmdir "$agents_skills_dir" 2>/dev/null || true
    rmdir "$agents_home" 2>/dev/null || true
  fi
fi

# 5. Enable Antigravity SessionStart and PostInvocation hooks on install
if [ "$action" = "install" ]; then
  echo "Would enable the squirrel-mode Antigravity lifecycle hooks in $hooks_file."
  if [ "$do_write" = "yes" ]; then
    installed_runtime=$(trusted_runtime_path)
    [ -n "$installed_runtime" ] || fail "bundled Antigravity runtime not found at $bundled_runtime"
    GEMINI_CONFIG_DIR="$gemini_config_dir" python3 "$installed_runtime" hooks-enable --target antigravity >/dev/null \
      || fail "Could not enable the Antigravity lifecycle hooks."
    echo "Enabled Antigravity lifecycle hooks in $hooks_file."
  fi

  # 6. Opt-in Antigravity CLI sandbox allowlist (--allow-sandbox)
  if [ "$allow_sandbox" = "yes" ]; then
    echo "Would add squirrel-mode sandbox allowlist entries to $antigravity_settings_file."
    if [ "$do_write" = "yes" ]; then
      sandbox_out=$(ANTIGRAVITY_CLI_SETTINGS="$antigravity_settings_file" python3 "$installed_runtime" sandbox-allow --target antigravity) \
        || fail "Could not configure Antigravity sandbox allowlist in $antigravity_settings_file."
      case "$sandbox_out" in
        *'"changed": true'*)
          echo "Updated Antigravity sandbox allowlist in $antigravity_settings_file."
          ;;
        *)
          echo "$antigravity_settings_file sandbox allowlist already up to date - nothing to do."
          ;;
      esac
    fi
  else
    planned_runtime="$agents_skills_dir/squirrel-checkpoint/squirrel.py"
    echo ""
    echo "Note: Antigravity CLI's terminal sandbox blocks \$HOME by default, so session-show/session-write fail unless allowlisted."
    echo "Re-run with --yes --allow-sandbox to add the minimal permissions.allow rules to $antigravity_settings_file, or add them manually:"
    echo "  \"read_file($planned_runtime)\""
    echo "  \"write_file($HOME/.squirrel/checkpoints)\""
  fi
fi

if [ "$do_write" = "no" ]; then
  echo ""
  echo "This was a dry run. Nothing was written. Re-run with --yes to apply the changes above."
fi
