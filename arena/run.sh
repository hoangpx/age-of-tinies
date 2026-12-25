#!/bin/sh
# Dùng: sh arena/run.sh AI_A AI_B "0 1 2 3" [số tiến trình song song]
cd "$(dirname "$0")/.."
GD="../Godot_v4.7.2-stable_win64.exe/Godot_v4.7.2-stable_win64_console.exe"
A=$1; B=$2; MAPS=${3:-"0 1 2 3"}; J=${4:-4}
OUT=$(mktemp)
for m in $MAPS; do echo "$m"; echo "$m --swap"; done | xargs -P "$J" -I{} sh -c '
  set -- {}
  timeout 900 "'"$GD"'" --headless --fixed-fps 20 --path . --script res://arena/arena.gd -- --a='"$A"' --b='"$B"' --map=$1 $2 --no-lobby --profile=arena_'"$A$B"'_$1$2 2>&1 | grep -E "^RESULT|Parse Error|SCRIPT ERROR" | head -5
' > "$OUT"
sort "$OUT"
echo "SUMMARY $A vs $B: A=$(grep -c 'winner=A' "$OUT") B=$(grep -c 'winner=B' "$OUT") draw=$(grep -c 'winner=draw' "$OUT")"
rm -f "$OUT"
