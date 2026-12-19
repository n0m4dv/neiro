#!/usr/bin/env bash
set -u -o pipefail

# U1: unified diagnostic gate report (no training, no weight updates).
# Collects: 5 core gates + longctx 512/2048/8192 + memory controller (auto)
# + memory-model diagnostic. Intended for 1 CPU eval.
#
# Usage:
#   taskset -c 1 env NEIRO_NCPU=1 bash tools/unified_gate.sh \
#     <ckpt_dir> [merges] [out_md]
#
# Exit code: 0 if script ran to completion (report written), non-zero on usage/internal error.
# Gate PASS/FAIL is recorded in the report, not by this script's exit code.

CKPT="${1:?usage: unified_gate.sh <ckpt_dir> [merges] [out_md]}"
MERGES="${2:-kokan/ru_v02/ids/merges.txt}"
OUT_MD="${3:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

STAMP="$(date +%Y%m%d_%H%M%S)"
TMP="/tmp/opencode/unified_gate_${STAMP}_$$"
mkdir -p "$TMP"
if [ -z "$OUT_MD" ]; then
  OUT_MD="/tmp/opencode/unified_gate_${STAMP}.md"
fi
mkdir -p "$(dirname "$OUT_MD")"

echo "== unified_gate =="
echo "ckpt=$CKPT"
echo "merges=$MERGES"
echo "tmp=$TMP"
echo "out=$OUT_MD"

# --- 1) Core gates ---
echo "-- core gates --"
CORE_LOG="$TMP/core_gates.log"
bash tools/eval_nano1.sh "$CKPT" "$MERGES" >"$CORE_LOG" 2>&1
CORE_RC=$?
CORE_LINES=$(grep -E '^PAIR_EVAL_BPE|^MATHBENCH accuracy|^NANO1_EVAL ' "$CORE_LOG" || true)
echo "$CORE_LINES"

# Parse core pass/fail (expected targets from eval_nano1.sh)
parse_pair() {
  local corpus="$1" idx="$2"
  grep '^PAIR_EVAL_BPE corpus='"$corpus" "$CORE_LOG" | sed -n "${idx}s/.* pairs=\([0-9]*\).* exact=\([0-9]*\).*/\2\/\1/p"
}
DIALOG=$(parse_pair "dialog.core.txt" 1)
MATH=$(parse_pair "mathanalysis.short.txt" 1)
ENRU_LM=$(parse_pair "enru.core.txt" 1)
ENRU_TOOL=$(parse_pair "enru.core.txt" 2)
MATHBENCH=$(grep '^MATHBENCH accuracy' "$CORE_LOG" | tail -n1 | sed -n 's/.* right= *\([0-9]*\).* total= *\([0-9]*\).*/\1\/\2/p')

core_ok=true
[ "$DIALOG" = "118/118" ] || core_ok=false
[ "$MATH" = "38/38" ] || core_ok=false
[ "$ENRU_LM" = "214/214" ] || core_ok=false
[ "$ENRU_TOOL" = "214/214" ] || core_ok=false
[ "$MATHBENCH" = "300/300" ] || core_ok=false
if [ $CORE_RC -ne 0 ]; then core_ok=false; fi

# --- 2) Longctx gate (diagnostic for current soup_g) ---
echo "-- longctx gate --"
LONGCTX_TSV="$TMP/longctx_gate.tsv"
LONGCTX_LOG="$TMP/longctx_gate.log"
# Формат eval ОБЯЗАН совпадать с форматом корпуса. Канонический longctx-
# curriculum (prep_longctx_bpe.py --compact) склеивает "\nОтвет:" в один
# токен 511. Без --compact stageF 5/5 превращается в 0/5 (2026-12-09).
# LONGCTX_COMPACT=0 — только для чекпоинтов, обученных non-compact.
FORMAT_ARG="--compact"
if [ "${LONGCTX_COMPACT:-1}" = "0" ]; then FORMAT_ARG=""; fi
python3 tools/longctx_eval.py "$CKPT" \
  --merges "$MERGES" \
  --distances 0,512,2048,8192 \
  --gate-distances 512,2048,8192 \
  --gate \
  --no-v2 \
  $FORMAT_ARG \
  --out "$LONGCTX_TSV" >"$LONGCTX_LOG" 2>&1
LONGCTX_RC=$?
tail -n 20 "$LONGCTX_LOG" || true
LONGCTX_LINES=$(grep '^LONGCTX ' "$LONGCTX_LOG" || true)
if [ $LONGCTX_RC -eq 0 ]; then longctx_ok=true; else longctx_ok=false; fi

# --- 3) Memory controller acceptance (Layer A, expected PASS) ---
echo "-- memory controller acceptance (auto) --"
MEM_CTRL_LOG="$TMP/memory_controller.log"
python3 tools/memory_accept.py \
  --model-dir "$CKPT" --merges "$MERGES" \
  --memory "$TMP/memory_accept.tsv" \
  --seeds 1,2,3 --facts 5 --distractors 1000 --threshold 50 --steps 8 \
  --mode auto --inject qa \
  --min-retrieval 1.0 --min-with-memory 1.0 >"$MEM_CTRL_LOG" 2>&1
MEM_CTRL_RC=$?
tail -n 20 "$MEM_CTRL_LOG" || true
MEM_CTRL_SUMMARY=$(grep -E '"median_|MEMORY_ACCEPT_GATE' "$MEM_CTRL_LOG" || true)
if [ $MEM_CTRL_RC -eq 0 ]; then mem_ctrl_ok=true; else mem_ctrl_ok=false; fi

# --- 4) Memory model diagnostic (expected FAIL until Layer B works) ---
echo "-- memory model diagnostic (model mode, expected FAIL on soup_g) --"
MEM_MODEL_LOG="$TMP/memory_model.log"
python3 tools/memory_model_probe.py \
  --model-dir "$CKPT" --merges "$MERGES" \
  --memory "$TMP/memory_model_probe.tsv" --steps 8 >"$TMP/memory_model_probe.json" 2>"$MEM_MODEL_LOG"
MEM_PROBE_RC=$?
python3 - "$TMP/memory_model_probe.json" >>"$MEM_MODEL_LOG" 2>&1 <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
for k,v in d["injects"].items():
    print(f"PROBE {k}: {v['ok']}/{v['total']}")
PY
python3 tools/memory_accept.py \
  --model-dir "$CKPT" --merges "$MERGES" \
  --memory "$TMP/memory_model_accept.tsv" \
  --seeds 1 --facts 3 --distractors 200 --threshold 50 --steps 8 \
  --mode model --inject qa >>"$MEM_MODEL_LOG" 2>&1
MEM_MODEL_ACCEPT_RC=$?
tail -n 30 "$MEM_MODEL_LOG" || true
MEM_MODEL_SUMMARY=$(grep -E 'PROBE |"median_|MEMORY_ACCEPT_GATE' "$MEM_MODEL_LOG" || true)
# Diagnostic: "ok" means we observed/ran it; PASS/FAIL is reported by content.
mem_model_probe_ok=false
if grep -q 'PROBE qa: [1-9]' "$MEM_MODEL_LOG"; then mem_model_probe_ok=true; fi
mem_model_accept_ok=false
# PASS means the model actually answered with-memory (median >= threshold) when thresholds are given.
# In this diagnostic we run without thresholds, so rc=0 only means "ran"; treat as FAIL unless probe shows >0.
if [ $MEM_MODEL_ACCEPT_RC -eq 0 ] && grep -q '"median_model_recall_with_memory": 1.0' "$MEM_MODEL_LOG"; then mem_model_accept_ok=true; fi
# also mark PASS if any probe format got >0/5 (future-proof)
if grep -Eq 'PROBE (qa|fact|memory_block): [1-9]' "$MEM_MODEL_LOG"; then mem_model_accept_ok=true; fi

# --- 5) Scratchpad / fantasy controller eval (M1, no weight updates) ---
echo "-- scratchpad/fantasy controller eval --"
SCRATCH_LOG="$TMP/scratchpad_eval.log"
SCRATCH_JSON="$TMP/scratchpad_eval.json"
python3 tools/scratchpad_eval.py \
  --model-dir "$CKPT" --merges "$MERGES" --steps 4 \
  --json-out "$SCRATCH_JSON" >"$SCRATCH_LOG" 2>&1
SCRATCH_RC=$?
tail -n 20 "$SCRATCH_LOG" || true
SCRATCH_SUMMARY=$(python3 - "$SCRATCH_JSON" 2>/dev/null <<'PY'
import json,sys
try:
    d=json.load(open(sys.argv[1]))
    print(f"SCRATCHPAD ok={d.get('ok')}/{d.get('total')} memory={d.get('memory_ok')} math={d.get('math_ok')} fallback={d.get('fallback_behavior_ok')}")
except Exception as e:
    print(f"SCRATCHPAD summary_error={e}")
PY
)
echo "$SCRATCH_SUMMARY"
scratch_ok=false
if [ $SCRATCH_RC -eq 0 ]; then scratch_ok=true; fi

# --- 6) Longctx retrieval controller (architecture, no weight updates) ---
echo "-- longctx controller (retrieval, no weight updates) --"
LC_LOG="$TMP/longctx_ctrl.log"
LC_JSON="$TMP/longctx_ctrl.json"
# mode=plain: после retrieval задаём вопрос в нативном dialog-формате (как pair_eval).
# compact-mode доступен для longctx-специалистов (--LONGCTX_CTRL_MODE=compact).
LC_MODE="${LONGCTX_CTRL_MODE:-plain}"
python3 tools/longctx_controller.py --model-dir "$CKPT" --merges "$MERGES" \
  --distances 0,512,2048,8192 --gate-distances 512,2048,8192 --gate --mode "$LC_MODE" \
  --json-out "$LC_JSON" >"$LC_LOG" 2>&1
LC_RC=$?
tail -n 10 "$LC_LOG" || true
LC_SUMMARY=$(grep -E 'LONGCTX_CTRL_(SUMMARY|GATE)' "$LC_LOG" || true)
lc_ok=false
if [ $LC_RC -eq 0 ]; then lc_ok=true; fi

# --- Report ---
CORE_STATUS="PASS"; $core_ok || CORE_STATUS="FAIL"
LONGCTX_STATUS="PASS"; $longctx_ok || LONGCTX_STATUS="FAIL"
MEM_CTRL_STATUS="PASS"; $mem_ctrl_ok || MEM_CTRL_STATUS="FAIL"
MEM_MODEL_STATUS="PASS"; $mem_model_accept_ok || MEM_MODEL_STATUS="FAIL (diagnostic)"
SCRATCH_STATUS="PASS"; $scratch_ok || SCRATCH_STATUS="FAIL"
LC_STATUS="PASS"; $lc_ok || LC_STATUS="FAIL"

ALL_GREEN=false
# product gate: core + memory-controller + scratchpad + longctx-controller
# native longctx remains diagnostic evidence (fails on 4096 receptive field)
if $core_ok && $mem_ctrl_ok && $scratch_ok && $lc_ok; then ALL_GREEN=true; fi

cat > "$OUT_MD" <<MD
# Unified gate report (U1)

- date: $(date -Iseconds)
- checkpoint: \`$CKPT\`
- merges: \`$MERGES\`
- runner: \`taskset -c 1 env NEIRO_NCPU=1 bash tools/unified_gate.sh ...\`
- scope: diagnostic, no training, no weight updates

## Summary

| Gate | Status | Notes |
|---|---|---|
| 5 core gates | **$CORE_STATUS** | dialog/math/enru_lm/enru_tool/mathbench |
| Longctx native 512/2048/8192 | **$LONGCTX_STATUS** | diagnostic: native KV gate (receptive_field=4096) |
| Longctx controller (retrieval) | **$LC_STATUS** | no-weight controller: retrieve needle, ask in native dialog format |
| Memory controller (Layer A, auto) | **$MEM_CTRL_STATUS** | deterministic controller answer contract |
| Memory model-side (diagnostic) | **$MEM_MODEL_STATUS** | expected FAIL on soup_g until Layer B; PASS only if model answers with-memory |
| Scratchpad/fantasy controller (M1) | **$SCRATCH_STATUS** | verified memory/math/model-fallback, no weight updates |
| Unified (all green) | **$( $ALL_GREEN && echo PASS || echo FAIL )** | requires core + memory-controller + scratchpad + longctx-controller PASS (native longctx/memory-model diagnostic) |

## Core gates

- dialog: ${DIALOG:-n/a} (target 118/118)
- math: ${MATH:-n/a} (target 38/38)
- enru_lm: ${ENRU_LM:-n/a} (target 214/214)
- enru_tool: ${ENRU_TOOL:-n/a} (target 214/214)
- mathbench: ${MATHBENCH:-n/a} (target 300/300)
- eval_nano1.sh rc: $CORE_RC

\`\`\`text
$CORE_LINES
\`\`\`

## Longctx gate

- rc: $LONGCTX_RC (0=PASS)
- distances: 0,512,2048,8192; gate distances: 512,2048,8192; mode: kv only (--no-v2)

\`\`\`text
$LONGCTX_LINES
\`\`\`

## Memory controller (Layer A)

- rc: $MEM_CTRL_RC (0=PASS)
- mode: auto, inject: qa, facts=5, distractors=1000, seeds=1,2,3, threshold=50

\`\`\`text
$MEM_CTRL_SUMMARY
\`\`\`

## Memory model-side (diagnostic)

- probe rc: $MEM_PROBE_RC
- accept(model) rc: $MEM_MODEL_ACCEPT_RC
- note: this is diagnostic; controller gate above is the Layer A contract.

\`\`\`text
$MEM_MODEL_SUMMARY
\`\`\`

## Scratchpad/fantasy controller (M1)

- rc: $SCRATCH_RC (0=PASS)
- note: external verified controller (memory lookup + simple math + model fallback). No weight updates.

\`\`\`text
$SCRATCH_SUMMARY
\`\`\`

## Raw logs

- core: $CORE_LOG
- longctx: $LONGCTX_LOG
- memory controller: $MEM_CTRL_LOG
- memory model: $MEM_MODEL_LOG
- scratchpad: $SCRATCH_LOG
- longctx tsv: $LONGCTX_TSV
MD

echo "== unified_gate report =="
echo "$OUT_MD"
echo "UNIFIED_GATE_DONE core=$CORE_STATUS longctx=$LONGCTX_STATUS mem_ctrl=$MEM_CTRL_STATUS mem_model=$MEM_MODEL_STATUS scratch=$SCRATCH_STATUS all_green=$( $ALL_GREEN && echo PASS || echo FAIL )"
