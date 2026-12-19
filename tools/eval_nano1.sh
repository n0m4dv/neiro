#!/usr/bin/env bash
# Протокол оценки neiromantik-1. Вызов:
#   tools/eval_nano1.sh kokan/weights/neiromantik-1/best > /tmp/opencode/nano1_gates.log
#
# dialog/analysis/enru-LM меряются LM-генерацией. С 2026-11-30 канонический
# протокол — tools/generate_v2_matched.nr: он повторяет prep_task_bpe.py и
# добавляет токен 10 после BPE. Старый generate_v2.nr доступен через
# NANO1_LM_GEN=models/neiromantik/generate_v2.nr.
# enru-tool меряется generate_v3.nr — это честно помеченная детерминированная
# ветка канонической линии, а не LM-понимание. mathbench не зависит от весов.
set -u
cd "$(dirname "$0")/.." || exit 1

MODEL="${1:-kokan/weights/neiromantik-1/best}"
MERGES="kokan/ru_v02/ids/merges.txt"
export NEIRO_NCPU="${NEIRO_NCPU:-4}"

echo "NANO1_EVAL model=$MODEL merges=$MERGES"
# Отсутствующая модель (например, live-прогон без best/) не должна тихо
# превращаться в 0/N: autonomous видел именно такой ложный gates-результат.
# Имена ровно те, что грузит generate_v2.nr: Wq_1, Wk_1, Wv_1, Wo_1 и т.д.
for f in We.nrw Wh.nrw Pp.nrw vocab.txt \
         Wq_1.nrw Wq_2.nrw Wq_3.nrw Wq_4.nrw \
         Wk_1.nrw Wk_2.nrw Wk_3.nrw Wk_4.nrw \
         Wv_1.nrw Wv_2.nrw Wv_3.nrw Wv_4.nrw \
         Wo_1.nrw Wo_2.nrw Wo_3.nrw Wo_4.nrw \
         Wf1a.nrw Wf1b.nrw Wf2a.nrw Wf2b.nrw \
         Wf3a.nrw Wf3b.nrw Wf4a.nrw Wf4b.nrw; do
    if [ ! -f "$MODEL/$f" ]; then
        echo "NANO1_EVAL ERROR: нет $MODEL/$f" >&2
        exit 2
    fi
done
# Канонический LM-генератор создаётся из models/neiromantik/generate_v2.nr
# и добавляет токен 10 после BPE. Явный NANO1_LM_GEN позволяет вернуть
# старый протокол; tool-ветка generate_v3 не меняется ни в одном случае.
if [ -z "${NANO1_LM_GEN:-}" ]; then
    python3 tools/gen_matched_generate.py >/dev/null || exit 2
    LM_GEN=tools/generate_v2_matched.nr
else
    LM_GEN="$NANO1_LM_GEN"
fi
for corpus in dialog.core.txt mathanalysis.short.txt enru.core.txt; do
    NEIROMANTIK_GEN="$LM_GEN" \
        python3 tools/pair_eval_bpe.py "$MODEL" "models/neiromantik/$corpus" "$MERGES" 128
done
NEIROMANTIK_GEN=models/neiromantik/generate_v3.nr \
    python3 tools/pair_eval_bpe.py "$MODEL" models/neiromantik/enru.core.txt "$MERGES" 128

# С 0.7.0.2: если gates провалены, в логе сразу видны причины промахов
# (повторы, уход в другой язык, обрезанный ответ) — без ручного разбора.
# Диагностика не меняет правила подсчёта: PAIR_EVAL_BPE выше остаётся gates.
if [ "${NANO1_DIAG:-1}" = "1" ]; then
    echo "NANO1_DIAG start limit=${NANO1_DIAG_LIMIT:-8}"
    for spec in "lm:dialog.core.txt" \
                "lm:mathanalysis.short.txt" \
                "lm:enru.core.txt" \
                "v3:enru.core.txt"; do
        if [ "${spec%%:*}" = "lm" ]; then
            gen="$LM_GEN"
        else
            gen="models/neiromantik/generate_v3.nr"
        fi
        corpus="models/neiromantik/${spec#*:}"
        env NEIRO_NCPU=1 python3 tools/diagnose_pairs_bpe.py \
            "$MODEL" "$corpus" "$MERGES" 128 \
            --limit "${NANO1_DIAG_LIMIT:-8}" --gen "$gen"
    done
    echo "NANO1_DIAG done"
fi

make mathbench MATH_BENCH_COUNT="${NANO1_MATH_COUNT:-300}"
echo "NANO1_EVAL DONE"
