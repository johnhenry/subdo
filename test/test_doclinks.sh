#!/usr/bin/env bash
# Doc-link lint: every relative markdown link in *.md must resolve to a real
# file in the repo. Catches the kind of rot that sets in after renames.
#
# Reports broken links with the source file and line number. Skips:
#   - external URLs (http://, https://, mailto:)
#   - in-page anchors (#section)
#   - links inside fenced code blocks (```...```)

set -uo pipefail
cd "$(dirname "$0")/.."

pass=0
fail=0
checked=0

# Collect markdown files we own (not in extracted_conversations).
# Avoid mapfile (bash 4+) for macOS bash 3.2 compatibility.
MD_FILES=()
while IFS= read -r line; do MD_FILES+=("$line"); done < <(
  find . -type f -name '*.md' \
    -not -path './extracted_conversations/*' \
    -not -path './node_modules/*' \
    -not -path './.git/*' | sort
)

[[ ${#MD_FILES[@]} -gt 0 ]] || { echo "no markdown files found"; exit 1; }

# strip_code_blocks: emit the file with ```...``` regions removed.
strip_code_blocks() {
  awk '
    /^```/ { in_block = !in_block; print ""; next }
    !in_block { print }
    in_block  { print "" }
  ' "$1"
}

# Extract every [text](target) where target doesn't start with http/mailto/#.
# Output: line<tab>target
# BSD awk (macOS default) doesn't support match(s,re,arr); use 2-arg match
# and parse the captured substring by hand.
extract_links() {
  local f="$1"
  strip_code_blocks "$f" | awk '
    {
      line = $0; lineno = NR
      while (match(line, /\[[^]]*\]\([^)]+\)/)) {
        chunk = substr(line, RSTART, RLENGTH)
        # extract target from "...](TARGET)"
        p = index(chunk, "](")
        target = substr(chunk, p + 2)
        sub(/\)$/, "", target)
        if (target !~ /^(https?:|mailto:|#)/) {
          printf "%d\t%s\n", lineno, target
        }
        line = substr(line, RSTART + RLENGTH)
      }
    }
  '
}

# url-decode: %20 → space, etc. We only care about %20, %23, %25, %2F.
decode() {
  printf '%s' "$1" | sed 's/%20/ /g; s/%23/#/g; s/%25/%/g; s/%2F/\//g'
}

for src in "${MD_FILES[@]}"; do
  src_dir="$(dirname "$src")"
  while IFS=$'\t' read -r lineno target; do
    [[ -z "$target" ]] && continue
    checked=$((checked+1))

    # strip in-doc anchor: file.md#section -> file.md
    path="${target%%#*}"
    [[ -z "$path" ]] && continue   # was a pure anchor (already filtered)

    decoded="$(decode "$path")"

    # Resolve relative to source file.
    if [[ "$decoded" = /* ]]; then
      resolved="$decoded"
    else
      resolved="$src_dir/$decoded"
    fi

    if [[ -e "$resolved" ]]; then
      pass=$((pass+1))
    else
      fail=$((fail+1))
      printf '  FAIL %s:%s -> %s  (resolved to: %s)\n' \
        "$src" "$lineno" "$target" "$resolved" >&2
    fi
  done < <(extract_links "$src")
done

echo "doc-link lint: checked $checked links across ${#MD_FILES[@]} files"
echo "  passed: $pass  failed: $fail"
exit "$fail"
