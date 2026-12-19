#!/bin/sh
# tools/profile.sh — советник по профилям и ёмкости под фактическое железо.
# Читает tools/hw.sh (только /proc, /sys, nvidia-smi) и печатает:
#   - три профиля замеров (p / physical / logical) и готовые команды bench;
#   - рекомендуемую ёмкость neiromantik (безопасную и максимум по RAM);
#   - подсказку по GPU (проверка: make gpu; интеграция: F4.3).
# Ничего не пишет на диск и не меняет состояние.

LC_ALL=C
export LC_ALL

ROOT=$(cd "$(dirname "$0")/.." && pwd)
HW=$(sh "$ROOT/tools/hw.sh" 2>/dev/null)

get() { printf '%s\n' "$HW" | sed -n "s/^$1:[[:space:]]*//p" | head -1; }

say() { printf '%s\n' "$*"; }

p_cpus=$(get p_cpus)
e_cpus=$(get e_cpus)
p_phys=$(get p_phys)
p_threads=$(get p_threads)
prof=$(get profiles)
physical=$(printf '%s\n' "$prof" | sed -n 's/.*physical=\([0-9]*\).*/\1/p')
logical=$(printf '%s\n' "$prof" | sed -n 's/.*logical=\([0-9]*\).*/\1/p')
mem_h=$(get memory)
threads=$(get threads)
gpu=$(get gpu)
gpu_mem=$(get gpu_mem_mib)
gpu_cc=$(get gpu_compute_cap)
nvcc=$(get gpu_nvcc)

[ -n "$p_cpus" ] || p_cpus=none
[ -n "$e_cpus" ] || e_cpus=none
[ -n "$p_phys" ] || p_phys=$physical
[ -n "$physical" ] || physical=0
[ -n "$logical" ] || logical=0
[ -n "$p_threads" ] || p_threads=1
p_smt=1
if [ "$p_phys" -gt 0 ] 2>/dev/null; then p_smt=$((p_threads / p_phys)); fi
[ "$p_smt" -ge 1 ] 2>/dev/null || p_smt=1

# список CPU из диапазонов "0-15,20,22"
expand() {
    printf '%s\n' "$1" | awk -F, '{
        for (i = 1; i <= NF; i++) {
            if ($i ~ /-/) { split($i, a, "-"); for (j = a[1]; j <= a[2]; j++) print j }
            else if ($i ~ /^[0-9]+$/) print $i
        }
    }'
}

# один логический CPU на P-ядро (SMT-близнец не грузим)
p_only=$(expand "$p_cpus" | awk -v step="$p_smt" 'NR % step == 1 { printf "%s%s", (n++ ? "," : ""), $0 }')
[ -n "$p_only" ] || p_only=0
# все физические: один поток на P-ядро + все E-ядра
e_all=$(expand "$e_cpus" | awk '{ printf "%s%s", (n++ ? "," : ""), $0 }')
e_n=$(expand "$e_cpus" | awk 'NF{n++} END{print n+0}')
if [ -n "$e_all" ]; then physical_list="$p_only,$e_all"; else physical_list="$p_only"; fi

say "profile_p: cpus=$p_only n=$p_phys"
say "profile_physical: cpus=$physical_list n=$physical"
say "profile_logical: cpus=all n=$logical"
if [ -n "$e_all" ]; then
    say "profile_e: cpus=$e_all n=$e_n"
    say "task_aux_e: taskset -c $e_all <команда>   # вспомогательные/фоновые задачи на E-ядрах"
    say "task_heavy_p: taskset -c $p_only env NEIRO_NCPU=$p_phys <команда>   # тяжёлые вычисления на P-ядрах"
else
    say "profile_e: cpus=none n=0"
fi
say "bench_p: taskset -c $p_only ./ni bench"
say "bench_physical: taskset -c $physical_list ./ni bench"
say "bench_logical: ./ni bench"
say "bench_default: используйте profile_logical только с подписью профиля; для КПД сравнивайте внутри одного профиля"

# --- ёмкость neiromantik -------------------------------------------------
# MemAvailable в GiB; берём из hw.sh строки memory: "62.6 GiB total, 60.0 GiB available"
mem_avail=$(printf '%s\n' "$mem_h" | sed -n 's/.*, \([0-9][0-9]*\.[0-9]\) GiB available.*/\1/p' | head -1)
[ -n "$mem_avail" ] || mem_avail=0
mem_mb=$(awk -v g="$mem_avail" 'BEGIN { printf "%d", g * 1024 }')

# V из метаданных текущего чекпоинта (если есть), иначе стартовый корпус
V=115
meta="$ROOT/kokan/weights/neiromantik/meta.txt"
if [ -f "$meta" ]; then
    vv=$(grep -o 'V=[0-9][0-9]*' "$meta" 2>/dev/null | head -1 | cut -d= -f2)
    [ -n "$vv" ] && V="$vv"
fi

# params = We(V*D) + Pp(T*D) + 2*(4D^2 + 2D*Dff) + Wh(D*V)
params_of() {
    awk -v V="$V" -v D="$1" -v F="$2" -v T="$3" 'BEGIN {
        p = V*D + T*D + 2*(4*D*D + 2*D*F) + D*V;
        printf "%d", p
    }'
}
mem_of() {
    # веса + состояние оптимизатора, MiB (лента считается отдельно, по окну)
    awk -v p="$1" 'BEGIN { printf "%.1f", p * 8 * 2 / 1048576 }'
}

# Безопасный старт: ~0.4 млн параметров на этой машине, максимум: по RAM.
case "$mem_mb" in
    ''|*[!0-9]*) mem_mb=0 ;;
esac
if [ "$mem_mb" -ge 48000 ] && [ "$threads" -ge 16 ]; then
    safe="128 512 128"; maxc="256 1024 256"
elif [ "$mem_mb" -ge 28000 ]; then
    safe="128 512 128"; maxc="256 1024 192"
elif [ "$mem_mb" -ge 14000 ]; then
    safe="96 384 96";   maxc="128 512 128"
elif [ "$mem_mb" -ge 7000 ]; then
    safe="64 256 64";   maxc="96 384 96"
else
    safe="32 64 64";    maxc="64 256 64"
fi

set -- $safe; sD=$1; sF=$2; sT=$3
set -- $maxc; mD=$1; mF=$2; mT=$3
sp=$(params_of "$sD" "$sF" "$sT")
mp=$(params_of "$mD" "$mF" "$mT")

say "nano_v: $V"
say "nano_safe: D=$sD Dff=$sF T=$sT params=$sp mem_mib=$(mem_of "$sp")"
say "nano_max: D=$mD Dff=$mF T=$mT params=$mp mem_mib=$(mem_of "$mp")"
say "nano_cmd_new: ./ni models/neiromantik/train.nr models/neiromantik/data.txt 50 kokan/weights/neiromantik-x10 new $sD $sF $sT"
say "nano_cmd_resume: ./ni models/neiromantik/train.nr models/neiromantik/data.txt 50 kokan/weights/neiromantik-x10 resume"
say "nano_note: память указана для весов+оптимизатора; лента автограда добавляет расход на окно (T); на 4 GiB берите nano_safe, на 32-64 GiB можно nano_max"

# --- GPU ---------------------------------------------------------------
if [ "${gpu_mem:-0}" != "0" ] 2>/dev/null; then
    say "gpu_path: $gpu, VRAM ${gpu_mem} MiB, cc=$gpu_cc, nvcc=${nvcc:-none}"
    say "gpu_cmd: make gpu   # CUDA-проба f32/f64 matmul, медиана"
    say "gpu_note: обучение neiromantik пока CPU (F4.3); GPU — внешний helper через exec, не libc в ni"
else
    say "gpu_path: none"
    say "gpu_note: GPU не обнаружена"
fi
