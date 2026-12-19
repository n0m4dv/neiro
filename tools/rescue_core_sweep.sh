#!/usr/bin/env bash
# rescue_core_sweep.sh — перемешать настоящие core-гейты (PAIR_EVAL_BPE) по
# чекпоинтам J1b (эпохи 40..6) и J1 (эпохи 19..1) после обнаружения бага
# парсера в j1_core_watch.sh (taL -1/head -1 хватал PAIR_DIAG вместо EVAL).
# SMT core 1, канон-генератор chainfix-matched (методология фазы 91).
# P-пул не трогает. TSV: /tmp/opencode/{j1b,j1}_core_fix.tsv
set -uo pipefail
cd /home/sen4x/neiro || exit 1
GEN=tools/generate_kv_chainfix_matched.nr

sweep() { # $1=run_dir $2=epoch_N $3=tsv
    local run="$1" name="$2" tsv="$3"
    local ck="$run/$name"
    [ -d "$ck" ] || return 0
    local out="/tmp/opencode/core_${run##*/}_${name}.log"
    NANO1_LM_GEN="$GEN" taskset -c 1 env NEIRO_NCPU=1 \
        bash tools/eval_nano1.sh "$ck" > "$out" 2>&1
    local dlg mth enru tool mb
    dlg=$(grep 'PAIR_EVAL_BPE corpus=dialog.core.txt' "$out" | grep -o 'exact=[0-9]*' | tail -1 | cut -d= -f2)
    mth=$(grep 'PAIR_EVAL_BPE corpus=mathanalysis' "$out" | grep -o 'exact=[0-9]*' | tail -1 | cut -d= -f2)
    enru=$(grep 'PAIR_EVAL_BPE corpus=enru.core.txt' "$out" | grep -o 'exact=[0-9]*' | head -1 | cut -d= -f2)
    tool=$(grep 'PAIR_EVAL_BPE corpus=enru.core.txt' "$out" | grep -o 'exact=[0-9]*' | tail -1 | cut -d= -f2)
    mb=$(grep 'MATHBENCH accuracy' "$out" | grep -o 'right= *[0-9]*' | head -1 | grep -o '[0-9]*$')
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$name" "${dlg:-?}" "${mth:-?}" \
        "${enru:-?}" "${tool:-?}" "${mb:-?}" >> "$tsv"
    echo "$(date '+%F %T') $run/$name: dialog=${dlg:-?} math=${mth:-?} enruLM=${enru:-?} tool=${tool:-?} mb=${mb:-?}" \
        | tee -a /tmp/opencode/rescue_sweep.log
}

# J1b: обратный порядок, самые информативные (финиш) первыми
T1=/tmp/opencode/j1b_core_fix.tsv
[ -f "$T1" ] || printf 'epoch\tdialog\tmath\tenru_lm\tenru_tool\tmathbench\n' > "$T1"
for n in $(seq 40 -1 6); do sweep kokan/runs/unified_j1b_imprint_v1 "epoch_$n" "$T1"; done
# J1: эпохи 1..19 (20-25 уже восстановлены из уцелевших логов: dialog 34-43)
T2=/tmp/opencode/j1_core_fix.tsv
[ -f "$T2" ] || printf 'epoch\tdialog\tmath\tenru_lm\tenru_tool\tmathbench\n' > "$T2"
for n in $(seq 19 -1 1); do sweep kokan/runs/unified_j1_v1 "epoch_$n" "$T2"; done
echo "RESCUE_DONE $(date)" >> /tmp/opencode/rescue_sweep.log
