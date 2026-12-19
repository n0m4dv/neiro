#!/usr/bin/env bash
# tools/context_watch.sh — монитор реальной выработки токенов сессии.
#
# Source of truth: HTTP /status движка strata (127.0.0.1:8080) — поле
# prompt_tokens против max_context 262144.
# ВЕРИФИЦИРОВАНО 2026-12-11 (тесты): prompt_tokens = суммарный промпт
# запроса; sqlite session_message.tokens: input = НЕкэшированная часть,
# cache.read = кэшированная, их СУММА = тот же prompt_tokens (пример:
# 767+218600=219367 до компакции — сходится с /status). Равная метрика,
# /status живее. ВАЖНО: harness-компакция сессии СБРАСЫВАЕТ контекст
# (219K -> ~30K): флаг-стадии должны сбрасываться при падении занятого %.
#
# Стадии (остаток контекста):
#   >= 92% занято (остаток 8%)  -> WARN: запись в лог + пометка в stderr;
#   >= 94% занято (остаток 6%)  -> AUTO-HANDOFF: запуск сессии-преемника
#     (opencode run --auto --model $MODEL) с самовосстанавливающимся
#     промптом (читает start.md, фазу, устав — продолжает работу).
#
# Ограничения (честно):
#   - /status глобален (--parallel 1): корректно для ОДНОЙ активной сессии;
#   - auto-handoff механичен: качество передачи = свежесть start.md,
#     которую пишут сами сессии (устав), а не этот скрипт;
#   - promт-шаблон создаётся при первом запуске, если файла нет.
#
# Usage: taskset -c 1 bash tools/context_watch.sh   (фон, E/S-ядро)
# Env:   WARN_PCT (92), HANDOFF_PCT (94), MAXCTX (262144),
#        HANDOFF_MODEL, HANDOFF_PROMPT_FILE, POLL (30 сек), LOG,
#        HANDOFF_LOCK, HANDOFF_LOCK_TTL (1800 c — защита от двойного спавна).
set -uo pipefail

MAXCTX="${MAXCTX:-262144}"
WARN_PCT="${WARN_PCT:-92}"        # остаток 8%
HANDOFF_PCT="${HANDOFF_PCT:-94}"  # остаток 6%
POLL="${POLL:-30}"
LOG="${LOG:-/tmp/opencode/context_watch.log}"
MODEL="${HANDOFF_MODEL:-strata/qwen4-35b-a3b-ud-iq4_xs}"
PROMPT_FILE="${HANDOFF_PROMPT_FILE:-/tmp/opencode/handoff_auto_prompt.txt}"
LOCK="${HANDOFF_LOCK:-/tmp/opencode/handoff.lock}"
LOCK_TTL="${HANDOFF_LOCK_TTL:-1800}"

# Самовосстанавливающийся промпт преемника (создаётся один раз).
if [ ! -f "$PROMPT_FILE" ]; then
cat > "$PROMPT_FILE" <<'PROMPT'
Ты — сессия-преемник neiro (/home/sen4x/neiro, ветка v0.2), запущена
автомонитором context_watch при остатке контекста <=6%. Сделай по порядку:
1. Прочитай start.md — ПОСЛЕДНЮЮ фазу (сверху вниз по нумерации) и устав
   (правила P-пула, коммит-дисциплина, handoff, развитие языка).
2. git log --oneline -8 — текущее состояние; pgrep -af train_v4 — идут ли
   прогон/вотчеры.
3. Продолжай работу согласно последней фазе/плану (если план ясен —
   исполняй; если решение за пользователем — зафиксируй вопрос в start.md
   и жди его ответа в логе сессии).
4. После каждого существенного шага — запись в start.md (новая фаза) +
   коммит (только sources/docs/tests; НИКОГДА kokan/, README.md, ni,
   asm/ni.o, asm/ni.asm, tochka_sborki/, __pycache__/, Qwen4/).
5. При остатке <=8% (мерь: curl -s 127.0.0.1:8080/status -> prompt_tokens
   / 262144) — зафиксируй состояние в start.md, закоммить, запусти
   следующего преемника: opencode run --auto --model
   "strata/qwen4-35b-a3b-ud-iq4_xs" "$(cat /tmp/opencode/handoff_auto_prompt.txt)".
Общайся по-русски, кратко, «по-братски»; культура честных FAIL;
stop-rule в силе (core-регресс => FAIL, тем же не повторять).
PROMPT
fi

echo "$(date '+%F %T') context-watch запущен (WARN ${WARN_PCT}%, HANDOFF ${HANDOFF_PCT}%, poll ${POLL}s, модель $MODEL)" >> "$LOG"

fired_warn=0
fired_handoff=0
fired_skip=0
n=0
while :; do
    s=$(curl -s -m 3 http://127.0.0.1:8080/status 2>/dev/null)
    pt=$(printf '%s' "$s" | python3 -c 'import sys,json
try:
    d=json.load(sys.stdin); print(int(d.get("prompt_tokens") or 0))
except Exception:
    print(0)' 2>/dev/null)
    pt="${pt:-0}"
    if [ "$pt" -gt 0 ]; then
        pct=$(( pt * 100 / MAXCTX ))
        # Компактоустойчивость: harness мог сжать контекст — заняло меньше
        # порога, сбрасываем флаг, иначе повторного WARN/HANDOFF не будет.
        if [ "$pct" -lt "$WARN_PCT" ]; then fired_warn=0; fi
        if [ "$pct" -lt "$HANDOFF_PCT" ]; then fired_handoff=0; fired_skip=0; fi
        # Хартбит раз в 10 опросов (~5 мин): доказательство жизни + текущее значение.
        n=$(( n + 1 ))
        if [ $(( n % 10 )) -eq 0 ]; then
            echo "$(date '+%F %T') ALIVE: занято ${pct}% (${pt}/${MAXCTX})" >> "$LOG"
        fi
        if [ "$pct" -ge "$WARN_PCT" ] && [ "$fired_warn" -eq 0 ]; then
            echo "$(date '+%F %T') WARN: занято ${pct}% (${pt}/${MAXCTX}) — остаток <100-${WARN_PCT}%= $(( 100 - pct ))%. Зафиксировать состояние в start.md!" >> "$LOG"
            fired_warn=1
        fi
        if [ "$pct" -ge "$HANDOFF_PCT" ] && [ "$fired_handoff" -eq 0 ]; then
            # Защита от двойного спавна: если преемник недавно поднят (lock
            # свежий), НЕ плодим второго — дубль-сессия = баг взаимодействия.
            lock_age=999999
            if [ -f "$LOCK" ]; then
                lock_age=$(( $(date +%s) - $(stat -c %Y "$LOCK") ))
            fi
            if [ "$lock_age" -lt "$LOCK_TTL" ]; then
                if [ "$fired_skip" -eq 0 ]; then
                    echo "$(date '+%F %T') HANDOFF deferred: lock свежий (${lock_age}s < ${LOCK_TTL}s) — преемник, вероятно, жив" >> "$LOG"
                    fired_skip=1
                fi
            else
                echo "$(date '+%F %T') HANDOFF: занято ${pct}% (${pt}/${MAXCTX}) — запуск сессии-преемника" >> "$LOG"
                touch "$LOCK"
                setsid nohup opencode run --auto --model "$MODEL" "$(cat "$PROMPT_FILE")" \
                    >> /tmp/opencode/handoff_auto.log 2>&1 &
                echo "$(date '+%F %T') HANDOFF: преемник запущен (pid $!)" >> "$LOG"
                fired_handoff=1
                fired_skip=0
            fi
        fi
    fi
    sleep "$POLL"
done