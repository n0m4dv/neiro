#!/usr/bin/env bash
# tools/autonomous_runner.sh — устойчивый прогон длинных стадий на недели.
#
# Идея: каждый шаг имеет маркер-файл. При запуске/рестарте (в том числе
# после перезагрузки HomeLab) уже промаркированные шаги пропускаются,
# упавшие — повторяются с задержкой, логи не растут бесконечно. Никакого
# автоматического промоушена весов и никакого git push: только расчёты,
# честные замеры и статус.
#
# План — поля через `|` (не таб: bash схлопывает пустые поля-табы):
#   name|command|marker|timeout_s|retries
# Внутри command не используйте '|' — возьмите '&&' или отдельный скрипт.
# Пример: tools/autonomous_plan.example
#
# Usage:
#   tools/autonomous_runner.sh [--plan FILE] [--run-dir DIR]
#                              [--only NAME] [--force] [--dry-run]
#   MIN_DISK_MIB=4096 RETRY_DELAY=120 tools/autonomous_runner.sh
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

PLAN="tools/autonomous_plan.example"
RUN_DIR="/tmp/opencode/autonomous"
ONLY=""
FORCE=0
DRY=0
MIN_DISK_MIB="${MIN_DISK_MIB:-2048}"
RETRY_DELAY="${RETRY_DELAY:-60}"
LOG_KEEP_BYTES="${LOG_KEEP_BYTES:-5242880}"

while [ $# -gt 0 ]; do
    case "$1" in
        --plan) PLAN="${2:?--plan нужен файл}"; shift 2 ;;
        --run-dir) RUN_DIR="${2:?--run-dir нужен каталог}"; shift 2 ;;
        --only) ONLY="${2:?--only нужно имя стадии}"; shift 2 ;;
        --force) FORCE=1; shift ;;
        --dry-run) DRY=1; shift ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "runner: неизвестный аргумент $1" >&2; exit 2 ;;
    esac
done

[ -r "$PLAN" ] || { echo "runner: нет плана $PLAN" >&2; exit 2; }
mkdir -p "$RUN_DIR/stages" || exit 1

# Один раннер на каталог: вторую копию не запускаем.
if command -v flock >/dev/null 2>&1; then
    exec 9>"$RUN_DIR/runner.lock"
    flock -n 9 || { echo "runner: уже работает другой процесс ($RUN_DIR)" >&2; exit 3; }
else
    if ! mkdir "$RUN_DIR/.lock" 2>/dev/null; then
        echo "runner: уже работает другой процесс ($RUN_DIR/.lock)" >&2
        exit 3
    fi
    trap 'rmdir "$RUN_DIR/.lock" 2>/dev/null || true' EXIT
fi

P_CPUS="$(sh tools/profile.sh | sed -n 's/^profile_p: cpus=\([^ ]*\).*/\1/p' | head -1)"
P_N="$(sh tools/profile.sh | sed -n 's/^profile_p: cpus=[^ ]* n=\([0-9]*\).*/\1/p' | head -1)"
[ -n "$P_CPUS" ] || P_CPUS=0
[ -n "$P_N" ] || P_N=1
export P_CPUS RUN_DIR
export NEIRO_NCPU="${NEIRO_NCPU:-$P_N}"
export LC_ALL=C

STATUS="$RUN_DIR/status.md"
TS() { date '+%F %T %Z'; }
say() { printf '%s %s\n' "$(TS)" "$*" | tee -a "$RUN_DIR/runner.log"; }
disk_mib() { df -Pm . | awk 'NR==2 {print $4}'; }

rotate() {
    f="$1"
    sz=$(wc -c < "$f" 2>/dev/null || echo 0)
    if [ "${sz:-0}" -gt "$LOG_KEEP_BYTES" ]; then
        tail -c "$LOG_KEEP_BYTES" "$f" > "$f.rot" && mv "$f.rot" "$f"
        say "rotate: $(basename "$f") > $LOG_KEEP_BYTES байт, оставлен хвост"
    fi
}

{
    printf '# Автономный прогон (%s)\n\n' "$(TS)"
    printf -- '- plan: `%s`\n- run_dir: `%s`\n- profile_p: `%s` (n=%s), NEIRO_NCPU=%s\n' \
        "$PLAN" "$RUN_DIR" "$P_CPUS" "$P_N" "$NEIRO_NCPU"
    printf -- '- disk_min: %s MiB, retry_delay: %s s\n\n' "$MIN_DISK_MIB" "$RETRY_DELAY"
    printf '| stage | status | attempts | elapsed_s | marker |\n|---|---|---|---|---|\n'
} > "$STATUS"

ok=0
fail=0
skip=0
while IFS='|' read -r name cmd marker tmo retries || [ -n "${name:-}" ]; do
    case "${name:-}" in ''|'#'*) continue ;; esac
    # '|' — не пробел, поэтому пустые поля (например, marker) сохраняются.
    tmo="${tmo:-0}"
    retries="${retries:-0}"
    # Маркеры в планах пишутся как `$RUN_DIR/...` и читаются read без
    # раскрытия: без подстановки раннер проверяет файл с буквальным `$RUN_DIR`
    # в имени и повторяет уже сделанную стадию.
    marker="${marker//'$RUN_DIR'/$RUN_DIR}"
    if [ -n "$ONLY" ] && [ "$name" != "$ONLY" ]; then continue; fi
    if [ "$FORCE" -eq 0 ] && [ -n "$marker" ] && [ -e "$marker" ]; then
        say "SKIP $name: маркер уже есть ($marker)"
        printf '| %s | SKIP | 0 | 0 | `%s` |\n' "$name" "$marker" >> "$STATUS"
        skip=$((skip + 1))
        continue
    fi

    avail=$(disk_mib)
    if [ "${avail:-0}" -lt "$MIN_DISK_MIB" ]; then
        say "STOP $name: мало места ${avail:-?} MiB < $MIN_DISK_MIB"
        printf '| %s | STOP (disk) | 0 | 0 | `%s` |\n' "$name" "$marker" >> "$STATUS"
        fail=$((fail + 1))
        break
    fi

    log="$RUN_DIR/stages/$name.log"
    : >> "$log"
    attempt=0
    rc=1
    t0=$SECONDS
    max=$((retries + 1))
    while [ "$attempt" -lt "$max" ]; do
        attempt=$((attempt + 1))
        say "RUN $name attempt=$attempt/$max timeout=${tmo}s"
        printf '\n===== %s attempt=%d =====\n' "$(TS)" "$attempt" >> "$log"
        if [ "$DRY" -eq 1 ]; then
            printf 'DRY RUN: %s\n' "$cmd" >> "$log"
            rc=0
        elif [ "$tmo" -gt 0 ] 2>/dev/null && command -v timeout >/dev/null 2>&1; then
            timeout -k 10s "${tmo}s" bash -lc "$cmd" >> "$log" 2>&1
            rc=$?
        else
            bash -lc "$cmd" >> "$log" 2>&1
            rc=$?
        fi
        rotate "$log"
        if [ "$DRY" -eq 1 ] || { [ "$rc" -eq 0 ] && { [ -z "$marker" ] || [ -e "$marker" ]; }; }; then
            rc=0
            break
        fi
        if [ "$attempt" -lt "$max" ]; then
            say "RETRY $name rc=$rc через ${RETRY_DELAY}s"
            sleep "$RETRY_DELAY"
        fi
    done
    el=$((SECONDS - t0))
    if [ "$rc" -eq 0 ] && { [ "$DRY" -eq 1 ] || [ -z "$marker" ] || [ -e "$marker" ]; }; then
        say "OK $name elapsed=${el}s"
        printf '| %s | OK | %d | %d | `%s` |\n' "$name" "$attempt" "$el" "$marker" >> "$STATUS"
        ok=$((ok + 1))
    else
        say "FAIL $name rc=$rc elapsed=${el}s (см. $log)"
        printf '| %s | FAIL rc=%s | %d | %d | `%s` |\n' "$name" "$rc" "$attempt" "$el" "$marker" >> "$STATUS"
        fail=$((fail + 1))
        # Дальнейшие стадии зависят от этой — не делаем вид, что всё хорошо.
        break
    fi
done < "$PLAN"

{
    printf '\nИтого: OK=%d SKIP=%d FAIL=%d (%s)\n' "$ok" "$skip" "$fail" "$(TS)"
    printf 'Промоушен канонической модели и git push раннером НЕ выполняются.\n'
} | tee -a "$STATUS" "$RUN_DIR/runner.log"

if [ "$fail" -eq 0 ]; then
    : > "$RUN_DIR/ALL_STAGES_DONE"
    say "ALL STAGES DONE"
    exit 0
fi
exit 1
