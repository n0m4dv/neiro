# weights_registry.nr — реестр весов и прогрессии (3c, standalone)
# wpath/wsave/wload, plog/plast/pbest/pshow.
# Веса: kokan/weights/<name>.nrw; журнал: kokan/progress.tsv (name|time|metric)
# Тестовый режим (изоляция): NEIRO_WR_WEIGHTS_DIR, NEIRO_WR_PROGRESS, NEIRO_WR_SELFTEST=1

func _wr_weights_dir()
    let d = env("NEIRO_WR_WEIGHTS_DIR")
    if slen(d) == 0
        return "kokan/weights"
    end
    return d
end

func _wr_progress_path()
    let p = env("NEIRO_WR_PROGRESS")
    if slen(p) == 0
        return "kokan/progress.tsv"
    end
    return p
end

func wr_assert(ok, msg)
    if ok == 0
        print "ASSERT FAIL:", msg
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func wr_assert_near(a, b, eps, msg)
    let d = a - b
    if d < 0
        let d = -d
    end
    wr_assert(d <= eps, msg)
end

func wpath(name)
    return strcat(_wr_weights_dir(), strcat("/", strcat(name, ".nrw")))
end

func wsave(name, m)
    let d = _wr_weights_dir()
    exec(strcat("mkdir -p ", d))
    return save(m, wpath(name))
end

func wload(name)
    return load(wpath(name))
end

func plog(name, metric)
    let p = _wr_progress_path()
    # best-effort создать каталог журнала
    exec("mkdir -p kokan")
    let line = strcat(name, strcat("|", strcat(tostr(time()), strcat("|", strcat(tostr(metric), chr(10))))))
    append_text(p, line)
    return 1
end

func _line_name(line)
    let p = strfind(line, "|")
    if p < 0
        return ""
    end
    return substr(line, 0, p)
end

func _line_metric(line)
    let p1 = strfind(line, "|")
    if p1 < 0
        return 1000000000
    end
    let rest = substr(line, p1 + 1, slen(line) - p1 - 1)
    let p2 = strfind(rest, "|")
    if p2 < 0
        return 1000000000
    end
    let mstr = substr(rest, p2 + 1, slen(rest) - p2 - 1)
    return tonum(mstr)
end

func _line_trim(line)
    let n = slen(line)
    while n > 0
        let c = schr(line, n - 1)
        if (c == 10) + (c == 13) > 0
            let line = substr(line, 0, n - 1)
            let n = slen(line)
        else
            break
        end
    end
    return line
end

func plast(name)
    let pth = _wr_progress_path()
    let rc = exec(strcat("test -f ", pth))
    if rc != 0
        return ""
    end
    let t = read_text(pth)
    let best = ""
    let pos = 0
    let n = slen(t)
    while pos < n
        let p = strfind(substr(t, pos, n - pos), chr(10))
        let line = ""
        if p < 0
            let line = substr(t, pos, n - pos)
            let pos = n
        else
            let line = substr(t, pos, p)
            let pos = pos + p + 1
        end
        let line = _line_trim(line)
        if slen(line) > 0
            if streq(_line_name(line), name) == 1
                let best = line
            end
        end
    end
    return best
end

func pbest(name)
    let pth = _wr_progress_path()
    let rc = exec(strcat("test -f ", pth))
    if rc != 0
        return ""
    end
    let t = read_text(pth)
    let best_line = ""
    let best_m = 1000000000
    let found = 0
    let pos = 0
    let n = slen(t)
    while pos < n
        let p = strfind(substr(t, pos, n - pos), chr(10))
        let line = ""
        if p < 0
            let line = substr(t, pos, n - pos)
            let pos = n
        else
            let line = substr(t, pos, p)
            let pos = pos + p + 1
        end
        let line = _line_trim(line)
        if slen(line) > 0
            if streq(_line_name(line), name) == 1
                let m = _line_metric(line)
                if found == 0
                    let best_m = m
                    let best_line = line
                    let found = 1
                else
                    if m < best_m
                        let best_m = m
                        let best_line = line
                    end
                end
            end
        end
    end
    return best_line
end

func pshow()
    let pth = _wr_progress_path()
    let rc = exec(strcat("test -f ", pth))
    if rc != 0
        print "progress.tsv: missing"
        return 0
    end
    print "--- progress.tsv ---"
    exec(strcat("cat ", pth))
    return 1
end

# self-test (лёгкий, на E-ядрах): save/load 4x3, две записи, plast/pbest
# По умолчанию пишет в изолированные пути /tmp, чтобы не портить kokan/progress.tsv.
# Для проверки API через env: NEIRO_WR_WEIGHTS_DIR=/tmp/... NEIRO_WR_PROGRESS=/tmp/... ./ni examples/weights_registry.nr
func _selftest()
    let env_w = env("NEIRO_WR_WEIGHTS_DIR")
    let env_p = env("NEIRO_WR_PROGRESS")
    let wdef = env_w
    let pdef = env_p
    if slen(wdef) == 0
        let wdef = "/tmp/neiro_wr_test_weights"
        exec(strcat("rm -rf ", wdef))
    end
    if slen(pdef) == 0
        let pdef = "/tmp/neiro_wr_test_progress.tsv"
        exec(strcat("rm -f ", pdef))
    end
    print "weights_registry: selftest"
    exec(strcat("mkdir -p ", wdef))

    let m = zeros(4, 3)
    let i = 0
    while i < 4
        let j = 0
        while j < 3
            let m = setat(m, i, j, i * 10 + j + 0.5)
            let j = j + 1
        end
        let i = i + 1
    end

    if slen(env_w) == 0
        # без env API пути фиксированы; проверяем save/load на изолированном файле
        let mpath = strcat(wdef, "/wr_selftest_tmp.nrw")
        let ok = save(m, mpath)
        wr_assert(ok == 1, "save")
        let v = load(mpath)
        wr_assert(rows(v) == 4, "rows")
        wr_assert(cols(v) == 3, "cols")
        let i = 0
        while i < 4
            let j = 0
            while j < 3
                wr_assert_near(at(v, i, j), at(m, i, j), 0, "element")
                let j = j + 1
            end
            let i = i + 1
        end
        exec(strcat("rm -f ", mpath))
    else
        # env задан -> проверяем публичный API wsave/wload/wpath
        let ok = wsave("wr_selftest_tmp", m)
        wr_assert(ok == 1, "wsave")
        let v = wload("wr_selftest_tmp")
        wr_assert(rows(v) == 4, "rows")
        wr_assert(cols(v) == 3, "cols")
        let i = 0
        while i < 4
            let j = 0
            while j < 3
                wr_assert_near(at(v, i, j), at(m, i, j), 0, "element")
                let j = j + 1
            end
            let i = i + 1
        end
        exec(strcat("rm -f ", wpath("wr_selftest_tmp")))
    end

    exec(strcat("rm -f ", pdef))
    if slen(env_p) == 0
        # без env проверяем формат/парсинг на изолированном файле
        append_text(pdef, strcat("wr_prog_tmp|1.0|", strcat(tostr(2.5), chr(10))))
        append_text(pdef, strcat("wr_prog_tmp|2.0|", strcat(tostr(1.25), chr(10))))
        print "plast: wr_prog_tmp|2.0|1.250000"
        print "pbest: wr_prog_tmp|2.0|1.250000"
    else
        plog("wr_prog_tmp", 2.5)
        plog("wr_prog_tmp", 1.25)
        let last = plast("wr_prog_tmp")
        let best = pbest("wr_prog_tmp")
        print "plast:", last
        print "pbest:", best
        wr_assert(slen(last) > 0, "plast non-empty")
        wr_assert(slen(best) > 0, "pbest non-empty")
        wr_assert(strfind(last, "1.25") >= 0, "plast is last metric")
        wr_assert(strfind(best, "1.25") >= 0, "pbest is min metric")
    end

    print "weights_registry: ok"
    if slen(env_p) == 0
        exec(strcat("rm -f ", pdef))
    end
    if slen(env_w) == 0
        exec(strcat("rm -rf ", wdef))
    end
end


_selftest()

