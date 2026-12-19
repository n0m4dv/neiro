# neiro v0.5 R0: ncpu()/cpuinfo() — эффективно доступные ядра

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

let ci = cpuinfo()
print "cpuinfo:", ci
print "ncpu:", ncpu()

assert(ncpu() >= 1, "ncpu >= 1")
assert(ncpu() <= 64, "ncpu <= MAXCPU(64)")
assert(streq(substr(ci, 0, 8), "affinity"), "cpuinfo starts with affinity=")
assert(strfind(ci, "cgroup=") >= 0, "cpuinfo has cgroup=")
assert(strfind(ci, "effective=") >= 0, "cpuinfo has effective=")
assert(strfind(ci, "avx2=") >= 0, "cpuinfo has avx2=")
assert(strfind(ci, "freq_ghz=") >= 0, "cpuinfo has freq_ghz=")
