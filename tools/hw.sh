#!/bin/sh
# tools/hw.sh — отчёт о железе для старта сессии neiro.
# Только чтение /proc, /sys и lscpu; без root и без сети.

LC_ALL=C
export LC_ALL

say() { printf '%s\n' "$*"; }

# --- модель и ISA -----------------------------------------------------
model=$(sed -n 's/^model name[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo | head -1)
[ -n "$model" ] || model=$(sed -n 's/^Hardware[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo | head -1)
vendor=$(sed -n 's/^vendor_id[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo | head -1)
flags=$(sed -n 's/^flags[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo | head -1)

has_flag() { case " $flags " in *" $1 "*) echo 1 ;; *) echo 0 ;; esac; }

say "model: ${model:-unknown}"
say "vendor: ${vendor:-unknown}"
say "avx2: $(has_flag avx2)"
say "avx512: $(has_flag avx512f)"
say "fma: $(has_flag fma)"
say "avx_vnni: $(has_flag avx_vnni)"

# --- топология (lscpu -p: без локализованных заголовков) --------------
topo=$(lscpu -p=CPU,CORE,SOCKET 2>/dev/null | grep -v '^#')
threads=$(printf '%s\n' "$topo" | grep -c '[0-9]')
cores=$(printf '%s\n' "$topo" | awk -F, 'NF>=2{print $3 ":" $2}' | sort -u | wc -l)
numa=$(lscpu 2>/dev/null | sed -n 's/^NUMA node(s):[[:space:]]*//p')
[ -n "$numa" ] || numa=1

say "cores: $cores"
say "threads: $threads"
say "numa_nodes: $numa"

# --- P-ядра и E-ядра (Intel hybrid) -----------------------------------
p_cpus=$(cat /sys/bus/event_source/devices/cpu_core/cpus 2>/dev/null)
e_cpus=$(cat /sys/bus/event_source/devices/cpu_atom/cpus 2>/dev/null)
p_n=0; e_n=0
if [ -n "$p_cpus" ]; then
    # число CPU в списке вида 0-15 или 0,2,4
    p_n=$(printf '%s\n' "$p_cpus" | awk -F, '{n=0; for(i=1;i<=NF;i++){if($i ~ /-/){split($i,a,"-"); n+=a[2]-a[1]+1} else n++} print n}')
fi
if [ -n "$e_cpus" ]; then
    e_n=$(printf '%s\n' "$e_cpus" | awk -F, '{n=0; for(i=1;i<=NF;i++){if($i ~ /-/){split($i,a,"-"); n+=a[2]-a[1]+1} else n++} print n}')
fi
say "p_cpus: ${p_cpus:-none}"
say "e_cpus: ${e_cpus:-none}"
say "p_threads: $p_n"
say "e_threads: $e_n"

# SMT у первого P-ядра: 0-1 -> 2
p_smt=1
if [ -n "$p_cpus" ]; then
    first_p=$(printf '%s\n' "$p_cpus" | cut -d, -f1 | cut -d- -f1)
    sib=$(cat "/sys/devices/system/cpu/cpu$first_p/topology/thread_siblings_list" 2>/dev/null)
    if [ -n "$sib" ]; then
        p_smt=$(printf '%s\n' "$sib" | awk -F, '{n=0; for(i=1;i<=NF;i++){if($i ~ /-/){split($i,a,"-"); n+=a[2]-a[1]+1} else n++} print n}')
    fi
fi
p_phys=0
[ "$p_smt" -gt 0 ] 2>/dev/null && p_phys=$((p_n / p_smt))
say "p_phys: $p_phys"
say "e_phys: $e_n"

# --- кэш (ALL-SIZE) ----------------------------------------------------
l1d=$(lscpu -C 2>/dev/null | awk '$1=="L1d"{print $3}')
l1i=$(lscpu -C 2>/dev/null | awk '$1=="L1i"{print $3}')
l2=$(lscpu -C 2>/dev/null | awk '$1=="L2"{print $3}')
l3=$(lscpu -C 2>/dev/null | awk '$1=="L3"{print $3}')
say "cache_l1d: ${l1d:-unknown}"
say "cache_l1i: ${l1i:-unknown}"
say "cache_l2: ${l2:-unknown}"
say "cache_l3: ${l3:-unknown}"

# --- память ------------------------------------------------------------
mem_total=$(awk '/^MemTotal:/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)
mem_avail=$(awk '/^MemAvailable:/{printf "%.1f GiB", $2/1048576}' /proc/meminfo)
say "memory: ${mem_total:-unknown} total, ${mem_avail:-unknown} available"

# --- GPU (NVIDIA/AMD, без root и без сети) -----------------------------
# Основной источник — nvidia-smi; fallback — lspci (только имя).
gpu_name=""; gpu_mem=""; gpu_used=""; gpu_cc=""; gpu_driver=""
gpu_util=""; gpu_power=""; gpu_power_cap=""
if command -v nvidia-smi >/dev/null 2>&1; then
    gq=$(nvidia-smi --query-gpu=name,memory.total,memory.used,compute_cap,driver_version,utilization.gpu,power.draw,power.limit --format=csv,noheader,nounits 2>/dev/null | head -1)
    if [ -n "$gq" ]; then
        gpu_name=$(printf '%s\n' "$gq" | cut -d, -f1 | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
        gpu_mem=$(printf '%s\n' "$gq" | cut -d, -f2 | tr -d ' ')
        gpu_used=$(printf '%s\n' "$gq" | cut -d, -f3 | tr -d ' ')
        gpu_cc=$(printf '%s\n' "$gq" | cut -d, -f4 | tr -d ' ')
        gpu_driver=$(printf '%s\n' "$gq" | cut -d, -f5 | tr -d ' ')
        gpu_util=$(printf '%s\n' "$gq" | cut -d, -f6 | tr -d ' ')
        gpu_power=$(printf '%s\n' "$gq" | cut -d, -f7 | tr -d ' ')
        gpu_power_cap=$(printf '%s\n' "$gq" | cut -d, -f8 | tr -d ' ')
    fi
fi
if [ -z "$gpu_name" ]; then
    gpu_name=$(lspci 2>/dev/null | grep -Ei 'vga|3d|display' | sed 's/.*: //' | head -1)
    [ -n "$gpu_name" ] && gpu_name="$gpu_name (no nvidia-smi)"
fi
nvcc_v=""
if command -v nvcc >/dev/null 2>&1; then
    nvcc_v=$(nvcc --version 2>/dev/null | sed -n 's/.*release \([0-9][0-9.]*\).*/\1/p' | head -1)
fi
say "gpu: ${gpu_name:-none}"
say "gpu_mem_mib: ${gpu_mem:-0}"
say "gpu_mem_used_mib: ${gpu_used:-0}"
say "gpu_compute_cap: ${gpu_cc:-unknown}"
say "gpu_driver: ${gpu_driver:-unknown}"
say "gpu_util_pct: ${gpu_util:-unknown}"
say "gpu_power_w: ${gpu_power:-unknown}/${gpu_power_cap:-unknown}"
say "gpu_nvcc: ${nvcc_v:-none}"

# --- частота и governor ------------------------------------------------
gov=$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null)
epp=$(cat /sys/devices/system/cpu/cpu0/cpufreq/energy_performance_preference 2>/dev/null)
fmax=$(cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq 2>/dev/null)
fmin=$(cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_min_freq 2>/dev/null)
[ -n "$fmax" ] && fmax=$((fmax / 1000)) || fmax=unknown
[ -n "$fmin" ] && fmin=$((fmin / 1000)) || fmin=unknown
say "governor: ${gov:-unknown}"
say "epp: ${epp:-unknown}"
say "freq_mhz: ${fmin}-${fmax}"

# --- доступность для процесса (ni cpuinfo) ----------------------------
if [ -x ./ni ]; then
    ./ni examples/cpu.nr 2>/dev/null | sed 's/^/ni_/'
else
    affinity=$(grep Cpus_allowed_list /proc/self/status 2>/dev/null | sed 's/.*:[[:space:]]*//')
    say "ni_affinity_list: ${affinity:-unknown}"
fi
cg_path=$(sed -n 's/^0:://p' /proc/self/cgroup | head -1)
[ -n "$cg_path" ] || cg_path=/
cg_dir=$cg_path
while [ "$cg_dir" != "/" ] && [ ! -f "/sys/fs/cgroup$cg_dir/cpu.max" ]; do
    cg_dir=$(dirname "$cg_dir")
done
quota=$(cat "/sys/fs/cgroup$cg_dir/cpu.max" 2>/dev/null)
[ -n "$quota" ] || quota=$(cat /sys/fs/cgroup/cpu.max 2>/dev/null)
say "cgroup_cpu_max: ${quota:-unknown}"
cpuset=$(cat "/sys/fs/cgroup${cg_path}/cpuset.cpus.effective" 2>/dev/null)
[ -n "$cpuset" ] || cpuset=$(cat /sys/fs/cgroup/cpuset.cpus.effective 2>/dev/null)
say "cpuset_effective: ${cpuset:-unknown}"
say "loadavg: $(cut -d' ' -f1-3 /proc/loadavg)"
say "psi_cpu: $(grep '^some' /proc/pressure/cpu 2>/dev/null | sed 's/^some[[:space:]]*//' || echo unknown)"

# --- профили для замеров ----------------------------------------------
logical=$threads
physical=$cores
homog=$p_phys
[ "$homog" -gt 0 ] 2>/dev/null || homog=$physical
say "profiles: p=$homog physical=$physical logical=$logical"
say "advice: на гибриде сравнивать отдельно p/physical/logical; N по умолчанию = logical (effective)"
if [ "${gpu_mem:-0}" != "0" ] 2>/dev/null; then
    say "advice_gpu: GPU найдена; проверка ускорителя — make gpu (CUDA-проба), путь интеграции — F4.3"
else
    say "advice_gpu: GPU не найдена или нет nvidia-smi; планировать только CPU"
fi
