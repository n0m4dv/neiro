#!/usr/bin/env bash
# tools/gate_matrix.sh — инструмент T1 (ТЗ doc/tz_20261213_neiromantik_working.md §5).
# Гейт-матрикс весов одной командой:
#   core: eval_nano1.sh (dialog/math/enru_lm/enru_tool/mathbench), SMT core 1;
#   longctx 512/1024: longctx_eval.py chainfix-генератор, E-ядро 16 (инфо-строки,
#     native longctx для 4k-модели — diagnostic, на rc не влияет).
# Отчёт: TSV + MD с delta к эталону (soupg: 118/38/214/214/300) + error-dump
# упавших пар (PAIR_EVAL_DUMP_FAIL -> <tag>.errors.txt). rc=0 только если все
# core-эталоны зелёные. Окружение: core на SMT core 1, longctx на E-ядре 16.
set -uo pipefail
cd /home/sen4x/neiro || exit 1

MODEL="${1:?usage: gate_matrix.sh <weights_dir> [tag]}"
TAG="${2:-$(basename "$MODEL")}"
OUT=/tmp/opencode/gate_matrix
mkdir -p "$OUT"
TSV="$OUT/$TAG.tsv"; MD="$OUT/$TAG.md"; ERR="$OUT/$TAG.errors.txt"
rm -f "$ERR"; : > "$ERR"   # файл всегда существует (кэш core-лога не создаёт dump)

REF_DIALOG=118; REF_MATH=38; REF_ENRU=214; REF_MB=300
RC=0

log() { echo "[gate_matrix $(date +%H:%M:%S)] $*"; }

row() { # gate value ref
  local g=$1 v=${2:-NA} r=$3 d=NA p=FAIL
  if [ "$v" != NA ] && [ -n "$v" ]; then
    d=$((v - r)); [ "$d" -ge 0 ] && p=PASS
  fi
  printf '%s\t%s\t%s\t%s\t%s\n' "$g" "$v" "$r" "$d" "$p" >> "$TSV"
  printf -- '- %s: %s / %s (delta %s) — %s\n' "$g" "$v" "$r" "$d" "$p" >> "$MD"
  [ "$p" = PASS ] || RC=1
}

printf 'gate\tvalue\tref\tdelta\tpass\n' > "$TSV"
{
  echo "# Gate matrix: $MODEL (tag=$TAG, $(date '+%F %T'))"
  echo
  echo "Эталон: doc/unified_gate_soupg_20261209_postlc.md (soupg/lm-pass)."
  echo
} > "$MD"

# --- core-матрикс (SMT core 1); полный DONE-лог переиспользуется (кэш) ---
log "core-матрикс: $MODEL"
CORE=/tmp/opencode/gate_matrix_core_$TAG.log
if [ -s "$CORE" ] && grep -q 'NANO1_EVAL DONE' "$CORE"; then
  log "core-лог $CORE уже полный — переиспользую (кэш)"
  CORE_RC=0
else
  rm -f "$CORE"
  PAIR_EVAL_DUMP_FAIL="$ERR" taskset -c 1 env NEIRO_NCPU=1 \
    NANO1_LM_GEN=tools/generate_kv_chainfix_matched.nr \
    bash tools/eval_nano1.sh "$MODEL" > "$CORE" 2>&1
  CORE_RC=$?
  log "core rc=$CORE_RC"
fi
# Парсинг: ТОЛЬКО полные eval-строки (pairs=N total=N); DIAG-строки (pairs=8)
# игнорируются (иначе enru_tool ловил diag exact=8); в 'right= 300' пробел
# после '=' — потому right берётся awk-полем, не grep -o (иначе пусто/NA).
ev() { grep "$1" "$CORE" | sed -n "${2}p"; }
ex() { grep -o 'exact=[0-9]*' | cut -d= -f2; }
dlg=$(ev 'corpus=dialog.core.txt pairs=118' 1 | ex)
mth=$(ev 'corpus=mathanalysis.short.txt pairs=38' 1 | ex)
enru=$(ev 'corpus=enru.core.txt pairs=214' 1 | ex)
tool=$(ev 'corpus=enru.core.txt pairs=214' 2 | ex)
mb=$(awk '/MATHBENCH accuracy/{for(i=1;i<NF;i++) if($i=="right=") v=$(i+1)} END{print v}' "$CORE")

# --- longctx 512/1024 (E-ядро 16, informational) ---
log "longctx 512,1024 (E-core 16)"
LCTX=/tmp/opencode/gate_matrix_lctx_$TAG.log
taskset -c 16 env NEIRO_NCPU=1 python3 tools/longctx_eval.py "$MODEL" \
  --distances 512,1024 --script generate_kv_chainfix.nr > "$LCTX" 2>&1
l512=$(grep 'distance=512' "$LCTX" | grep -o 'exact=[0-9]*' | tail -1 | cut -d= -f2)
l1024=$(grep 'distance=1024' "$LCTX" | grep -o 'exact=[0-9]*' | tail -1 | cut -d= -f2)

# --- отчёт ---
row dialog "$dlg" $REF_DIALOG
row math "$mth" $REF_MATH
row enru_lm "$enru" $REF_ENRU
row enru_tool_inv "$tool" $REF_ENRU
row mathbench "$mb" $REF_MB
{
  echo "- longctx512 (INFO): ${l512:-NA} / нативный diagnostic (ref 4k-модели не цель)"
  echo "- longctx1024 (INFO): ${l1024:-NA} / ship-цель отдельным гейтом"
  echo
  echo "core rc=$CORE_RC; logs: $CORE, $LCTX; errors: $ERR"
  echo "error-dump упавших пар: $(wc -l < "$ERR" 2>/dev/null || echo 0) строк"
} >> "$MD"

log "итог: TSV=$TSV MD=$MD rc=$RC"
cat "$TSV"
exit $RC