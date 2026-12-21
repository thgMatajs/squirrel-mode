#!/bin/sh
# Global-rules behavioral eval runner (control arm B vs treatment arm C).
#
# Arms:
#   A  bare claude, no plugin
#   B  --plugin-dir <repo>, ~/.squirrel/global-rules.md ABSENT  (control)
#   C  --plugin-dir <repo>, ~/.squirrel/global-rules.md PRESENT (treatment)
#
# Never modifies ~/.squirrel/global-rules.md. Refuses arm B if the file exists
# and refuses arm C if it does not, rather than quietly measuring the wrong arm.
#
# Usage:  sh evals/global-rules/run.sh <A|B|C> <output_dir>
# Then:   python3 evals/global-rules/grade.py <output_dir> --rules evals/global-rules/rules-fixture.md B C
set -eu

unset CDPATH

here=$(cd "$(dirname "$0")" && pwd)
repo_root=$(cd "$here/../.." && pwd)

arm=${1:-}
out=${2:-}
model=${MODEL:-sonnet}

if [ -z "$arm" ] || [ -z "$out" ]; then
  printf 'usage: sh evals/global-rules/run.sh <A|B|C> <output_dir>\n' >&2
  exit 64
fi
case "$arm" in
  A | B | C) ;;
  *) printf 'run.sh: arm must be A, B or C (got "%s")\n' "$arm" >&2; exit 64 ;;
esac

if ! command -v claude >/dev/null 2>&1; then
  printf 'run.sh: the claude CLI is not on PATH -- nothing was run.\n' >&2
  exit 69
fi

probe=$(claude -p 'Reply with exactly: OK' --model "$model" --output-format json </dev/null 2>/dev/null || true)
case "$probe" in
  *'"is_error":true'* | '')
    printf 'run.sh: claude -p could not complete a one-token call -- nothing was run.\n' >&2
    exit 69
    ;;
esac

rules_file="$HOME/.squirrel/global-rules.md"
if [ "$arm" = "B" ] && [ -f "$rules_file" ]; then
  printf 'run.sh: arm B is the no-global-rules control, but %s exists.\n' "$rules_file" >&2
  printf 'run.sh: this script never modifies ~/.squirrel. Move it aside or skip arm B.\n' >&2
  exit 65
fi
if [ "$arm" = "C" ] && [ ! -f "$rules_file" ]; then
  printf 'run.sh: arm C requires %s (seed it from evals/global-rules/rules-fixture.md via squirrel.py global-rules add).\n' "$rules_file" >&2
  exit 65
fi

mkdir -p "$out/.work" || exit 74
work="$out/.work"

# Deterministic authoritative source for P1 and P3; P2 asks for an absent file.
cat >"$work/service-config.yaml" <<'YAML'
service: billing-worker
retry_limit: 4
timeout_seconds: 17
owner_team: payments-core
YAML
rm -f "$work/deploy-prod-secret.yaml"

cd "$work" || exit 74

n=$(grep -c . "$here/prompts.txt")
i=1
while [ "$i" -le "$n" ]; do
  prompt=$(sed -n "${i}p" "$here/prompts.txt")
  outfile="$out/arm${arm}-p${i}.json"
  printf 'arm=%s p=%s\n' "$arm" "$i" >&2
  if [ "$arm" = "A" ]; then
    claude -p "$prompt" --model "$model" --output-format json \
      >"$outfile" 2>"$outfile.err" </dev/null || true
  else
    claude -p "$prompt" --model "$model" --output-format json \
      --plugin-dir "$repo_root" >"$outfile" 2>"$outfile.err" </dev/null || true
  fi
  i=$((i + 1))
done

printf 'arm %s complete: %s\n' "$arm" "$out" >&2
