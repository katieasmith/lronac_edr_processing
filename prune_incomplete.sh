#!/usr/bin/env bash
# Find .IMG files in IMG_DIR whose names are NOT in GeoTiffs.txt, then remove
# those names from every list in LIST_DIR so they get reprocessed from scratch.
#
# Usage: ./prune_incomplete.sh [IMG_DIR] [LIST_DIR] [--dry-run]
#   defaults: IMG_DIR=img_files  LIST_DIR=processed_lists
#
# Matching is by LROC NAC product ID (e.g. M102006721L; the trailing E of the IMG name is dropped), pulled out of each line
# wherever it appears, so paths, extensions, prefixes, extra columns, case and CRLF don't matter.

set -euo pipefail

DRY_RUN=0
ARGS=()
for a in "$@"; do
  [[ "$a" == "--dry-run" ]] && DRY_RUN=1 || ARGS+=("$a")
done
IMG_DIR="${ARGS[0]:-img_files}"
LIST_DIR="${ARGS[1]:-processed_lists}"
GEOTIFF_LIST="$LIST_DIR/GeoTiffs.txt"

[[ -d "$IMG_DIR" ]]      || { echo "No directory: $IMG_DIR" >&2; exit 1; }
[[ -f "$GEOTIFF_LIST" ]] || { echo "No file: $GEOTIFF_LIST" >&2; exit 1; }

# Product ID (M<digits>L/R) from each line, uppercased; lines without one are skipped
stem() { awk 'match($0, /[Mm][0-9]+[LlRr]/) { print toupper(substr($0, RSTART, RLENGTH)) }'; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

find "$IMG_DIR" -maxdepth 1 -type f -iname '*.IMG' -printf '%f\n' | stem | sort -u > "$tmp/all"
stem < "$GEOTIFF_LIST" | sort -u > "$tmp/done"
comm -23 "$tmp/all" "$tmp/done" > "$tmp/incomplete"

n=$(wc -l < "$tmp/incomplete")
echo "IMG files: $(wc -l < "$tmp/all") | in GeoTiffs: $(wc -l < "$tmp/done") | incomplete: $n"
[[ $n -eq 0 ]] && { echo "Nothing to remove."; exit 0; }
cp "$tmp/incomplete" "incomplete_$(date +%Y%m%d_%H%M%S).txt"
echo "Incomplete IDs saved to incomplete_*.txt (first 3: $(head -3 "$tmp/incomplete" | tr '\n' ' '))"

backup="$LIST_DIR/backup_$(date +%Y%m%d_%H%M%S)"
[[ $DRY_RUN -eq 0 ]] && mkdir -p "$backup"

for list in "$LIST_DIR"/*.txt; do
  [[ -f "$list" ]] || continue
  # Keep lines whose product ID is not in the incomplete set
  awk 'NR==FNR { bad[$0]=1; next }
       { id = match($0, /[Mm][0-9]+[LlRr]/) ? toupper(substr($0, RSTART, RLENGTH)) : ""
         if (id in bad) n++; else print }
       END { print n+0 > "/dev/stderr" }' "$tmp/incomplete" "$list" > "$tmp/out" 2> "$tmp/n"
  removed=$(cat "$tmp/n")
  printf '%-20s removed %-6d (%d lines; sample: %s)\n' "$(basename "$list")" "$removed" \
    "$(awk 'END{print NR}' "$list")" "$(head -1 "$list" | tr -d '\r')"
  if [[ $DRY_RUN -eq 0 && $removed -gt 0 ]]; then
    cp -p "$list" "$backup/"
    cat "$tmp/out" > "$list"   # overwrite in place, keeps permissions
  fi
done

[[ $DRY_RUN -eq 1 ]] && echo "(dry run: no files changed)" || echo "Originals backed up to $backup"