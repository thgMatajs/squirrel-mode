#!/bin/sh
# check-stale-checkpoint.sh - Stop hook.
#
# RN-07: Lightweight, non-blocking Stop hook that reminds the model to
# update its session checkpoint if meaningful state-changing work
# happened in the current turn and the checkpoint is missing or stale.
#
# Contract:
#   - Reads Claude Code Stop hook JSON from stdin (`session_id`, `cwd`,
#     `transcript_path`, `stop_hook_active`).
#   - Fails open silently (exit 0, empty stdout) when `stop_hook_active`
#     is true, any required field is missing/invalid, `transcript_path`
#     is a symlink / unreadable / not a regular file, or the checkpoint
#     directory/file is a symlink.
#   - Inspects the current turn in `transcript_path` (since the last
#     real user prompt) for meaningful state-changing tool calls
#     (Write, Edit, MultiEdit, Bash with git commit/merge/push/mv/rm,
#     or SendMessage/agent delegation), excluding writes to
#     ~/.squirrel/checkpoints/.
#   - Emits a single-line non-blocking JSON `systemMessage` when
#     meaningful work occurred and the checkpoint is absent or stale;
#     otherwise stays silent.
#   - Always exits 0.
set -eu

unset CDPATH

# extract_top_level_string <json> <key>: top-level-only JSON string
# extractor (no-jq fallback), matching check-off-flag.sh and
# load-profile.sh.
extract_top_level_string() {
  printf '%s\n' "$1" | SQUIRREL_JSON_KEY="$2" LC_ALL=C awk '
    function take_raw(   s, seg, bs, closed) {
      s = ""
      while (i <= m) {
        seg = part[i]
        bs = 0
        if (match(seg, /\\+$/)) { bs = RLENGTH }
        closed = (i < m)
        i = i + 1
        if (closed == 0) { unterminated = 1; return s seg }
        if (bs % 2 == 1) { s = s seg "\""; continue }
        return s seg
      }
      unterminated = 1
      return s
    }
    function decode(s,   out, p, nx) {
      if (index(s, "\\") == 0) { return s }
      out = ""
      while (1) {
        p = index(s, "\\")
        if (p == 0) { return out s }
        out = out substr(s, 1, p - 1)
        nx = substr(s, p + 1, 1)
        if (nx == "n") { out = out "\n" }
        else if (nx == "t") { out = out "\t" }
        else if (nx == "r") { out = out "\r" }
        else if (nx == "b") { out = out sprintf("%c", 8) }
        else if (nx == "f") { out = out sprintf("%c", 12) }
        else if (nx == "\"") { out = out "\"" }
        else if (nx == "\\") { out = out "\\" }
        else if (nx == "/") { out = out "/" }
        else { out = out "\\" nx }
        s = substr(s, p + 2)
      }
    }
    { buf = buf $0 "\n" }
    END {
      key = ENVIRON["SQUIRREL_JSON_KEY"]
      m = split(buf, part, "[\"]")
      depth = 0
      found = 0
      val = ""
      have_prev = 0
      prev_str = ""
      prev_depth = 0
      expect_value = 0
      unterminated = 0
      i = 1
      while (i <= m) {
        o = part[i]
        gsub(/[ \t\r\n]/, "", o)
        if (have_prev == 1 && substr(o, 1, 1) == ":") {
          if (o == ":" && prev_depth == 1 && prev_str == key) { expect_value = 1 }
        }
        have_prev = 0
        t = o
        opens = gsub(/[{[]/, "", t)
        t = o
        closes = gsub(/[]}]/, "", t)
        depth = depth + opens - closes
        i = i + 1
        if (i > m) { break }
        raw = take_raw()
        if (unterminated == 1) { break }
        if (expect_value == 1) { found = 1; val = decode(raw); expect_value = 0 }
        else { prev_str = raw; prev_depth = depth; have_prev = 1 }
      }
      if (found == 1) { printf "%s", val }
    }
  ' 2>/dev/null || true
}

extract_field() {
  json=$1
  key=$2
  if command -v jq >/dev/null 2>&1; then
    if val=$(printf '%s' "$json" | jq -r --arg k "$key" '(.[$k] // empty)' 2>/dev/null); then
      if [ "$val" != "null" ] && [ -n "$val" ]; then
        printf '%s' "$val"
        return 0
      fi
    fi
  fi
  extract_top_level_string "$json" "$key"
}

is_stop_hook_active() {
  json=$1
  if command -v jq >/dev/null 2>&1; then
    if val=$(printf '%s' "$json" | jq -r 'if .stop_hook_active == true or .stop_hook_active == "true" then "true" else "" end' 2>/dev/null); then
      [ "$val" = "true" ] && return 0
      return 1
    fi
  fi
  val=$(printf '%s\n' "$json" | LC_ALL=C awk '
    function take_raw(   s, seg, bs, closed) {
      s = ""
      while (i <= m) {
        seg = part[i]
        bs = 0
        if (match(seg, /\\+$/)) { bs = RLENGTH }
        closed = (i < m)
        i = i + 1
        if (closed == 0) { unterminated = 1; return s seg }
        if (bs % 2 == 1) { s = s seg "\""; continue }
        return s seg
      }
      unterminated = 1
      return s
    }
    { buf = buf $0 "\n" }
    END {
      m = split(buf, part, "[\"]")
      depth = 0
      found = ""
      have_prev = 0
      prev_str = ""
      prev_depth = 0
      expect_str = 0
      unterminated = 0
      i = 1
      while (i <= m) {
        o = part[i]
        gsub(/[ \t\r\n]/, "", o)
        if (have_prev == 1 && substr(o, 1, 1) == ":" && prev_depth == 1 && prev_str == "stop_hook_active") {
          if (o == ":") { expect_str = 1 }
          else if (o ~ /^:true([,}]|$)/) { found = "true" }
          else { found = "" }
        }
        have_prev = 0
        t = o
        opens = gsub(/[{[]/, "", t)
        t = o
        closes = gsub(/[]}]/, "", t)
        depth = depth + opens - closes
        i = i + 1
        if (i > m) { break }
        raw = take_raw()
        if (unterminated == 1) { break }
        if (expect_str == 1) {
          if (raw == "true") { found = "true" } else { found = "" }
          expect_str = 0
        } else {
          prev_str = raw; prev_depth = depth; have_prev = 1
        }
      }
      if (found == "true") { printf "true" }
    }
  ' 2>/dev/null || true)
  [ "$val" = "true" ]
}

sanitize_session_id() {
  raw=$1
  case "$raw" in
    '') return 1 ;;
  esac
  case "$raw" in
    *[!A-Za-z0-9_-]*) return 1 ;;
  esac
  if [ "${#raw}" -gt 128 ]; then
    return 1
  fi
  printf '%s' "$raw"
  return 0
}

compute_hash() {
  str=$1
  if command -v cksum >/dev/null 2>&1; then
    printf '%s' "$str" | cksum | awk '{print $1}'
  else
    printf '%s' "$str" | od -An -v -tu1 | awk '
      { for (i = 1; i <= NF; i++) { h = (h * 31 + $i) % 1000000007 } }
      END { printf "%d", h }
    '
  fi
}

resolve_project_root() {
  rpr_cwd=$1
  if [ -n "$rpr_cwd" ] && [ -d "$rpr_cwd" ] && command -v git >/dev/null 2>&1; then
    if rpr_common=$(unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_CEILING_DIRECTORIES GIT_DISCOVERY_ACROSS_FILESYSTEM GIT_NAMESPACE; git -C "$rpr_cwd" rev-parse --git-common-dir 2>/dev/null) && [ -n "$rpr_common" ]; then
      case "$rpr_common" in
        /*) ;;
        *) rpr_common="$rpr_cwd/$rpr_common" ;;
      esac
      if [ -d "$rpr_common" ]; then
        rpr_resolved=$(cd -P -- "$rpr_common" 2>/dev/null && pwd -P) || rpr_resolved=""
        if [ -n "$rpr_resolved" ]; then
          case "$rpr_resolved" in
            */.git) rpr_resolved=${rpr_resolved%/.git} ;;
          esac
          [ -n "$rpr_resolved" ] || rpr_resolved="/"
          printf '%s' "$rpr_resolved"
          return 0
        fi
      fi
    fi
  fi
  if [ -n "$rpr_cwd" ] && [ -d "$rpr_cwd" ]; then
    rpr_resolved=$(cd -P -- "$rpr_cwd" 2>/dev/null && pwd -P) || rpr_resolved=""
    if [ -n "$rpr_resolved" ]; then
      printf '%s' "$rpr_resolved"
      return 0
    fi
  fi
  case "$rpr_cwd" in
    ?*/)
      while :; do
        case "$rpr_cwd" in
          ?*/) rpr_cwd=${rpr_cwd%/} ;;
          *) break ;;
        esac
      done
      ;;
  esac
  printf '%s' "$rpr_cwd"
}

project_slug() {
  cwd_in=$1
  root=$(resolve_project_root "$cwd_in") || root="$cwd_in"
  if [ "$root" = "/" ]; then
    base="root"
  else
    base=$(basename "$root" 2>/dev/null) || base=""
  fi
  [ -n "$base" ] || base="root"
  safe_base=$(printf '%s' "$base" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-')
  [ -n "$safe_base" ] || safe_base="root"
  hash=$(compute_hash "$root")
  [ -n "$hash" ] || hash="0"
  printf '%s-%s' "$safe_base" "$hash"
}

checkpoint_slug_dir_untrusted() {
  candidate_slug_dir=$1
  if [ -L "$candidate_slug_dir" ]; then
    return 0
  fi
  parent_checkpoints_dir=${candidate_slug_dir%/*}
  if [ -n "$parent_checkpoints_dir" ] && [ "$parent_checkpoints_dir" != "$candidate_slug_dir" ]; then
    if [ -L "$parent_checkpoints_dir" ]; then
      return 0
    fi
  fi
  return 1
}

scan_transcript_jq() {
  tx_path=$1
  home_dir=$2
  ckpt_file=$3
  ckpt_suffix=$4
  jq -r '
    def is_user_prompt:
      ((.type? == "user") or (.message?.role? == "user") or (.role? == "user"))
      and (.toolUseResult? == null)
      and ((.message?.content? // .content?) | if type == "array" then (any(.[]; .type? == "tool_result") | not) else true end);
    def tool_uses:
      [
        (.message?.content? // .content? // empty | if type == "array" then .[] else empty end | select(.type? == "tool_use")),
        (select(.type? == "tool_use") | .),
        (select(.tool_name? != null) | {name: .tool_name, input: (.tool_input // {})})
      ];
    if is_user_prompt then "USER_TURN"
    else (tool_uses[] | "TOOL\t" + ((.name // "") | (if type == "string" then . else "" end) | gsub("[\\r\\n\\t]+"; " ")) + "\t" + ((.input?.file_path? // .input?.path? // "") | (if type == "string" then . else "" end) | gsub("[\\r\\n\\t]+"; " ")) + "\t" + ((.input?.command? // "") | (if type == "string" then . else "" end) | gsub("[\\r\\n\\t]+"; " ")))
    end
  ' "$tx_path" 2>/dev/null | SQUIRREL_HOME="$home_dir" SQUIRREL_CKPT_FILE="$ckpt_file" SQUIRREL_CKPT_SUFFIX="$ckpt_suffix" LC_ALL=C awk '
    BEGIN {
      FS = "\t"
      home_dir = ENVIRON["SQUIRREL_HOME"]
      ckpt_file = ENVIRON["SQUIRREL_CKPT_FILE"]
      ckpt_suffix = ENVIRON["SQUIRREL_CKPT_SUFFIX"]
      has_meaningful = 0
      stale_in_turn = 0
    }
    $1 == "USER_TURN" {
      has_meaningful = 0
      stale_in_turn = 0
      next
    }
    $1 == "TOOL" {
      name = $2
      fpath = $3
      cmd = $4
      if (name == "Write" || name == "Edit" || name == "MultiEdit") {
        if (fpath == ckpt_file ||
            (home_dir != "" && index(fpath, home_dir "/.squirrel/checkpoints/") == 1) ||
            index(fpath, "~/.squirrel/checkpoints/") == 1 ||
            index(fpath, "/.squirrel/checkpoints/") > 0) {
          if (fpath == ckpt_file ||
              fpath == "~/.squirrel/checkpoints/" ckpt_suffix ||
              (length(fpath) >= length("/.squirrel/checkpoints/" ckpt_suffix) &&
               substr(fpath, length(fpath) - length("/.squirrel/checkpoints/" ckpt_suffix) + 1) == "/.squirrel/checkpoints/" ckpt_suffix)) {
            stale_in_turn = 0
          }
          next
        }
        has_meaningful = 1
        stale_in_turn = 1
        next
      }
      if (name == "Bash") {
        if (cmd ~ /squirrel\.py[[:space:]]+session-write/) {
          stale_in_turn = 0
          next
        }
        if (cmd ~ /(^|[[:space:];|&(])(git([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]-][^[:space:]]*)?)*[[:space:]]+(commit|merge|push)|mv|rm)([[:space:];|&)]|$)/) {
          has_meaningful = 1
          stale_in_turn = 1
        }
        next
      }
      if (name == "SendMessage" || name == "send_message" || name == "Agent" || name == "Task") {
        has_meaningful = 1
        stale_in_turn = 1
        next
      }
    }
    END {
      printf "%d %d", has_meaningful, stale_in_turn
    }
  ' 2>/dev/null
}

scan_transcript_awk() {
  tx_path=$1
  home_dir=$2
  ckpt_file=$3
  ckpt_suffix=$4
  SQUIRREL_HOME="$home_dir" SQUIRREL_CKPT_FILE="$ckpt_file" SQUIRREL_CKPT_SUFFIX="$ckpt_suffix" LC_ALL=C awk '
    function extract_str(line, key,   pat, s, rest, p, c, esc, out) {
      pat = "\"" key "\"[[:space:]]*:[[:space:]]*\""
      if (!match(line, pat)) { return "" }
      rest = substr(line, RSTART + RLENGTH)
      out = ""
      esc = 0
      for (p = 1; p <= length(rest); p++) {
        c = substr(rest, p, 1)
        if (esc == 1) {
          if (c == "n" || c == "t" || c == "r") { out = out " " }
          else { out = out c }
          esc = 0
        } else if (c == "\\") {
          esc = 1
        } else if (c == "\"") {
          return out
        } else {
          out = out c
        }
      }
      return out
    }
    function process_tool(seg,   name, fpath, cmd) {
      name = extract_str(seg, "name")
      if (name == "") { name = extract_str(seg, "tool_name") }
      if (name == "Write" || name == "Edit" || name == "MultiEdit") {
        fpath = extract_str(seg, "file_path")
        if (fpath == "") { fpath = extract_str(seg, "path") }
        if (fpath == ckpt_file ||
            (home_dir != "" && index(fpath, home_dir "/.squirrel/checkpoints/") == 1) ||
            index(fpath, "~/.squirrel/checkpoints/") == 1 ||
            index(fpath, "/.squirrel/checkpoints/") > 0) {
          if (fpath == ckpt_file ||
              fpath == "~/.squirrel/checkpoints/" ckpt_suffix ||
              (length(fpath) >= length("/.squirrel/checkpoints/" ckpt_suffix) &&
               substr(fpath, length(fpath) - length("/.squirrel/checkpoints/" ckpt_suffix) + 1) == "/.squirrel/checkpoints/" ckpt_suffix)) {
            stale_in_turn = 0
          }
          return
        }
        has_meaningful = 1
        stale_in_turn = 1
        return
      }
      if (name == "Bash") {
        cmd = extract_str(seg, "command")
        if (cmd ~ /squirrel\.py[[:space:]]+session-write/) {
          stale_in_turn = 0
          return
        }
        if (cmd ~ /(^|[[:space:];|&(])(git([[:space:]]+-[^[:space:]]+([[:space:]]+[^[:space:]-][^[:space:]]*)?)*[[:space:]]+(commit|merge|push)|mv|rm)([[:space:];|&)]|$)/) {
          has_meaningful = 1
          stale_in_turn = 1
        }
        return
      }
      if (name == "SendMessage" || name == "send_message" || name == "Agent" || name == "Task") {
        has_meaningful = 1
        stale_in_turn = 1
        return
      }
    }
    BEGIN {
      home_dir = ENVIRON["SQUIRREL_HOME"]
      ckpt_file = ENVIRON["SQUIRREL_CKPT_FILE"]
      ckpt_suffix = ENVIRON["SQUIRREL_CKPT_SUFFIX"]
      has_meaningful = 0
      stale_in_turn = 0
    }
    {
      if (($0 ~ /"type"[[:space:]]*:[[:space:]]*"user"/ || $0 ~ /"role"[[:space:]]*:[[:space:]]*"user"/) &&
          $0 !~ /"type"[[:space:]]*:[[:space:]]*"tool_result"/ &&
          $0 !~ /"toolUseResult"[[:space:]]*:/) {
        has_meaningful = 0
        stale_in_turn = 0
        next
      }
      rest = $0
      matched_tool_use = 0
      while (match(rest, /"type"[[:space:]]*:[[:space:]]*"tool_use"/)) {
        matched_tool_use = 1
        after = substr(rest, RSTART + RLENGTH)
        if (match(after, /"type"[[:space:]]*:[[:space:]]*"tool_use"/)) {
          seg = substr(after, 1, RSTART - 1)
          rest = substr(after, RSTART)
        } else {
          seg = after
          rest = ""
        }
        process_tool(seg)
      }
      if (matched_tool_use == 0 && $0 ~ /"tool_name"[[:space:]]*:/) {
        process_tool($0)
      }
    }
    END {
      printf "%d %d", has_meaningful, stale_in_turn
    }
  ' "$tx_path" 2>/dev/null
}

STALE_MSG='{"systemMessage": "squirrel-mode: checkpoint may be stale after meaningful work this turn; update it if Doing or Next changed."}'

decide() {
  input=$(cat)

  if is_stop_hook_active "$input"; then
    return 0
  fi

  raw_session_id=$(extract_field "$input" "session_id")
  session_id=$(sanitize_session_id "$raw_session_id") || return 0
  [ -n "$session_id" ] || return 0

  cwd=$(extract_field "$input" "cwd")
  [ -n "$cwd" ] || return 0

  transcript_path=$(extract_field "$input" "transcript_path")
  [ -n "$transcript_path" ] || return 0
  if [ -L "$transcript_path" ] || [ ! -f "$transcript_path" ] || [ ! -r "$transcript_path" ]; then
    return 0
  fi

  home_dir="${HOME:-}"
  [ -n "$home_dir" ] || return 0

  slug=$(project_slug "$cwd")
  ckpt_name="$session_id.md"
  slug_dir="$home_dir/.squirrel/checkpoints/$slug"
  checkpoint_file="$slug_dir/$ckpt_name"
  ckpt_suffix="$slug/$ckpt_name"

  if checkpoint_slug_dir_untrusted "$slug_dir"; then
    return 0
  fi
  if [ -L "$checkpoint_file" ]; then
    return 0
  fi

  scan_result=""
  if command -v jq >/dev/null 2>&1; then
    scan_result=$(scan_transcript_jq "$transcript_path" "$home_dir" "$checkpoint_file" "$ckpt_suffix") || scan_result=""
  fi
  if [ -z "$scan_result" ]; then
    scan_result=$(scan_transcript_awk "$transcript_path" "$home_dir" "$checkpoint_file" "$ckpt_suffix") || scan_result=""
  fi

  has_meaningful=${scan_result%% *}
  stale_in_turn=${scan_result#* }
  case "$has_meaningful" in
    0 | 1) ;;
    *) return 0 ;;
  esac
  case "$stale_in_turn" in
    0 | 1) ;;
    *) return 0 ;;
  esac

  if [ "$has_meaningful" -eq 0 ]; then
    return 0
  fi

  if [ ! -f "$checkpoint_file" ]; then
    printf '%s' "$STALE_MSG"
    return 0
  fi

  if [ -n "$(find "$checkpoint_file" -newer "$transcript_path" 2>/dev/null)" ]; then
    return 0
  fi

  if [ "$stale_in_turn" -eq 0 ]; then
    return 0
  fi

  printf '%s' "$STALE_MSG"
  return 0
}

if output=$(decide 2>/dev/null); then
  :
else
  output=""
fi

if [ -n "$output" ]; then
  printf '%s\n' "$output"
fi
exit 0
