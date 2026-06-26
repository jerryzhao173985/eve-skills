#!/usr/bin/env bash
# Validate the eve skill: structure, routing resolution, relative-link integrity,
# and cleanliness. Exits non-zero on any failure. Runs in CI on every push.
set -euo pipefail
cd "$(dirname "$0")/.."

SK="eve"
fail=0
note() { printf '  %s\n' "$1"; }

echo "== 1. required structure =="
for f in \
  "$SK/SKILL.md" \
  "$SK/AGENTS.md" \
  "$SK/references/pipeline.md" \
  "$SK/references/components/index.md" \
  "$SK/references/verification.md"; do
  if [ -f "$f" ]; then note "ok   $f"; else note "MISS $f"; fail=1; fi
done

echo "== 2. routing resolution (every references/… path in SKILL.md exists) =="
routes=$(grep -oE 'references/[A-Za-z0-9/_-]+\.md' "$SK/SKILL.md" | sort -u)
n=0
while IFS= read -r ref; do
  [ -z "$ref" ] && continue
  n=$((n + 1))
  [ -e "$SK/$ref" ] || { note "BROKEN ROUTE: $SK/$ref"; fail=1; }
done <<< "$routes"
note "checked $n routed paths"

echo "== 3. relative links resolve (every ./x and ../x .md/.mdx link) =="
checked=0
while IFS= read -r f; do
  dir=$(dirname "$f")
  links=$(grep -oE '\.\.?/(([A-Za-z0-9_-]+/)?[A-Za-z0-9_-]+)\.(md|mdx)' "$f" | sort -u || true)
  while IFS= read -r link; do
    [ -z "$link" ] && continue
    checked=$((checked + 1))
    ( cd "$dir" && [ -e "$link" ] ) || { note "BROKEN LINK: $f -> $link"; fail=1; }
  done <<< "$links"
done < <(find "$SK/references" -name '*.md')
note "checked $checked relative links"

echo "== 4. component catalog ↔ routing parity =="
comp_files=$(ls "$SK"/references/components/*.md | grep -v '/index.md' | wc -l | tr -d ' ')
comp_routed=$(grep -oE 'references/components/[a-z-]+\.md' "$SK/SKILL.md" | grep -v '/index.md' | sort -u | wc -l | tr -d ' ')
note "component files: $comp_files   routed in SKILL.md: $comp_routed"
[ "$comp_files" = "$comp_routed" ] || { note "MISMATCH: every component must be routed from SKILL.md"; fail=1; }

echo "== 5. no stray operational state / OS cruft =="
if find "$SK" \( -name '.omc' -o -name '.DS_Store' \) | grep -q .; then
  note "STRAY files present under $SK/"; fail=1
else
  note "clean"
fi

echo
if [ "$fail" -eq 0 ]; then echo "ALL CHECKS PASSED"; else echo "CHECKS FAILED"; exit 1; fi
