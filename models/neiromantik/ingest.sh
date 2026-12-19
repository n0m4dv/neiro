#!/bin/sh
# neiromantik ingest: pickup materials from inbox -> append to corpus -> move/delete
# Usage: sh models/neiromantik/ingest.sh [--delete] [--out corpus.txt]
#   --delete : remove ingested files instead of moving to processed/
#   --out F  : target corpus file (default: models/neiromantik/data.txt)
# Env: NEIROMANTIK_INBOX / NEIROMANTIK_PROCESSED — переопределить каталоги
#      (удобно для тестов и для нестандартной раскладки).
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BASE="$ROOT/models/neiromantik"
INBOX="${NEIROMANTIK_INBOX:-$BASE/inbox}"
PROCESSED="${NEIROMANTIK_PROCESSED:-$BASE/processed}"
OUT="${NEIROMANTIK_DATA:-$BASE/data.txt}"
MODE="move"

while [ $# -gt 0 ]; do
  case "$1" in
    --delete) MODE="delete" ;;
    --out) [ $# -ge 2 ] || { echo "ingest: --out требует путь" >&2; exit 1; }; OUT="$2"; shift ;;
    *) echo "usage: $0 [--delete] [--out corpus.txt]" >&2; exit 1 ;;
  esac
  shift
done

mkdir -p "$INBOX" "$PROCESSED" "$(dirname "$OUT")"

found=0
for f in "$INBOX"/*.txt "$INBOX"/*.md "$INBOX"/*.text; do
  [ -f "$f" ] || continue
  found=1
  echo "ingest: $f -> $OUT"
  # basic extraction/normalization: ensure trailing newline
  cat "$f" >> "$OUT"
  printf '\n' >> "$OUT"
  if [ "$MODE" = "delete" ]; then
    rm -f "$f"
    echo "  removed"
  else
    ts=$(date +%Y%m%d_%H%M%S 2>/dev/null || echo ts)
    bn=$(basename "$f")
    mv "$f" "$PROCESSED/${ts}_${bn}"
    echo "  moved to $PROCESSED/"
  fi
done

if [ "$found" -eq 0 ]; then
  echo "no materials in $INBOX (*.txt, *.md, *.text)"
  exit 0
fi

echo "done. corpus: $OUT"
