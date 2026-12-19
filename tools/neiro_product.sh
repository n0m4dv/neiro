#!/usr/bin/env bash
# tools/neiro_product.sh — двухмодельный продукт neiro-product-v1 (option 2, фаза 95).
#
# Два верифицированных источника, БЕЗ ретрейна (решение пользователя, фаза 94):
#
#   core    kokan/weights/neiromantik-1.5-lm-pass/best  (soup_g)
#           рантайм: tools/generate_v2_matched.nr (matched-протокол, токен 10
#           после BPE — канон с 2026-11-30);
#           гейты (перемерены 2026-12-11): dialog 118/118, math 38/38,
#           enru LM 214/214, enru tool 214/214, mathbench 300/300 — ALL GREEN;
#           longctx: 0/3 FAIL (известная граница; продукт её не обещает).
#
#   longctx kokan/weights/neiromantik-longctx-s1/best  (S1/epoch_20, H-цепь)
#           рантайм: models/neiromantik/generate_kv_chainfix.nr;
#           гейты (перемерены 2026-12-11): exact@512/1024/2048 = 1/1/1 (prefix 38);
#           core СТЁРТ (1/118, 0/38, 0/214 — фаза 91) — НЕ использовать для core.
#           Формат промпта: иголка + filler + cue «Ответ:» (как longctx_eval.py);
#           свободный чат модель не обучалась.
#
# Usage:
#   tools/neiro_product.sh core "<prompt>" [steps]
#   tools/neiro_product.sh longctx "<prompt с cue «Ответ:»>" [steps]
#   tools/neiro_product.sh gates core        # полный core-набор (eval_nano1.sh)
#   tools/neiro_product.sh gates longctx     # exact@512/1024/2048 (longctx_eval.py --gate)
#
# Порядок аргументов ./ni (верифицирован pair_eval_bpe.py / longctx_eval.py):
#   ./ni <gen.nr> <model_dir> <prompt> <steps> <temp> <topk> <topp> <seed> <rep> <rep_window> <stop_nl>
# декодирование каноническое greedy: temp=0 topk=0 topp=0 seed=-1 rep=0 rep_window=8.
set -eu
cd "$(dirname "$0")/.." || exit 1

MERGES="kokan/ru_v02/ids/merges.txt"
CORE_DIR="kokan/weights/neiromantik-1.5-lm-pass/best"
LC_DIR="kokan/weights/neiromantik-longctx-s1/best"
NI=./ni

mode="${1:?usage: neiro_product.sh core|longctx|gates <...>}"
shift || true

gen_run() { # <gen> <model_dir> <prompt> <steps> <stop_nl>
    NEIROMANTIK_BPE_MERGES="$MERGES" NEIRO_NCPU="${NEIRO_NCPU:-1}" \
        "$NI" "$1" "$2" "$3" "$4" 0 0 0 -1 0 8 "$5"
}

case "$mode" in
    core)
        prompt="${1:?usage: neiro_product.sh core \"<prompt>\" [steps]}"
        steps="${2:-64}"
        # matched-протокол: канонический генератор + stop_nl=1 (как pair_eval_bpe)
        python3 tools/gen_matched_generate.py >/dev/null
        gen_run tools/generate_v2_matched.nr "$CORE_DIR" "$prompt" "$steps" 1
        ;;
    longctx)
        prompt="${1:?usage: neiro_product.sh longctx \"<prompt с cue Ответ:>\" [steps]}"
        steps="${2:-64}"
        # H-цепь рантайм; stop_nl=0: cue «Ответ:» стоит непосредственно перед ответом
        gen_run models/neiromantik/generate_kv_chainfix.nr "$LC_DIR" "$prompt" "$steps" 0
        ;;
    gates)
        which="${1:?usage: neiro_product.sh gates core|longctx}"
        case "$which" in
            core)
                exec bash tools/eval_nano1.sh "$CORE_DIR"
                ;;
            longctx)
                exec taskset -c "${E_CORE:-16}" env NEIRO_NCPU=1 \
                    python3 tools/longctx_eval.py "$LC_DIR" \
                    --distances 512,1024,2048 --script generate_kv_chainfix.nr \
                    --compact --no-v2 --gate --gate-distances 512,1024,2048 \
                    --out /tmp/opencode/neiro_product_gates_longctx.tsv
                ;;
            *) echo "gates: только core|longctx" >&2; exit 2 ;;
        esac
        ;;
    *)
        echo "neiro_product: режимы core|longctx|gates" >&2
        exit 2
        ;;
esac
