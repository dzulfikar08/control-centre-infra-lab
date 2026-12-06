#!/usr/bin/env bash
# Run real commands and render their output as a terminal-style PNG for the docs.
#   scripts/shot-cmd.sh <name> "<title>" "<cmd line 1>
#   <cmd line 2>"
# Every line is echoed as "$ line" and then executed (lines starting with '#' are shown as comments).
# Writes docs/screenshots/<name>.txt (the raw output, kept as evidence) and <name>.png.
set -uo pipefail
cd "$(dirname "$0")/.."
name=$1 title=$2 script=$3
out=docs/screenshots; mkdir -p "$out"
txt="$out/$name.txt"; : > "$txt"
while IFS= read -r line; do
  [ -z "$line" ] && continue
  if [[ $line == \#* ]]; then echo "$line" >> "$txt"; continue; fi
  echo "\$ $line" >> "$txt"
  bash -c "$line" >> "$txt" 2>&1 || true
done <<< "$script"
cat "$txt"
node tools/shot/shot.mjs term "$out/$name.png" "$title" "$txt" >/dev/null
echo "-> $out/$name.png"
