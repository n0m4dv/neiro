# ui.nr — простой статус neiro (ni ui [ru|en] [once|watch] [target_epochs])
# Показывает версию, язык, железо, профиль/нагрузку и метрики nano.
# 3c/п.2: секция books — best/meta.txt, последняя строка history.txt,
# оценка темпа/ETA по логу /tmp/opencode/nano_books_long.log: improved-эпохи
# текущего прогона (после последнего "previous epochs=" / chunk-заголовка)
# и время жизни процесса обучения (ps etimes; у resume-блоков лога нет
# таймстампов). Эпохи считаются только по улучшениям, поэтому темп и ETA —
# консервативная оценка сверху.
# target_epochs (3-й аргумент) — цель эпох текущего чанка для ETA; без него
# печатается только темп. Работает без внешних зависимостей; при отсутствии
# файлов печатает "-".

func trim_nl(s)
    let n = slen(s)
    while n > 0
        let c = schr(s, n - 1)
        if (c == 10) + (c == 13) > 0
            let s = substr(s, 0, n - 1)
            let n = slen(s)
        else
            break
        end
    end
    return s
end

func first_line(path)
    let rc = exec(strcat("test -f ", path))
    if rc != 0
        return "-"
    end
    let t = read_text(path)
    let p = strfind(t, chr(10))
    if p < 0
        return trim_nl(t)
    end
    return trim_nl(substr(t, 0, p))
end

# значение key= из meta.txt; разделитель строк там — литерал "\n"
# (train.nr пишет его как chr(92)+chr(110), не реальный перевод строки)
func meta_get(t, key)
    let nl2 = strcat(chr(92), chr(110))
    let kv = strcat(key, "=")
    let start = -1
    let p = strfind(t, strcat(nl2, kv))
    if p >= 0
        let start = p + slen(nl2) + slen(kv)
    end
    let q = strfind(t, strcat(chr(10), kv))
    if q >= 0
        if (start < 0) + (q + 1 + slen(kv) < start) > 0
            let start = q + 1 + slen(kv)
        end
    end
    if strfind(t, kv) == 0
        if (start < 0) + (slen(kv) < start) > 0
            let start = slen(kv)
        end
    end
    if start < 0
        return "-"
    end
    let rest = substr(t, start, slen(t) - start)
    let e = strfind(rest, nl2)
    let r = strfind(rest, chr(10))
    if r >= 0
        if (e < 0) + (r < e) > 0
            let e = r
        end
    end
    if e < 0
        return trim_nl(rest)
    end
    return trim_nl(substr(rest, 0, e))
end

# последняя позиция needle в t (или -1)
func last_pos(t, needle)
    let p = strfind(t, needle)
    let last = -1
    let off = 0
    while p >= 0
        let last = off + p
        let skip = p + slen(needle)
        let t = substr(t, skip, slen(t) - skip)
        let off = off + skip
        let p = strfind(t, needle)
    end
    return last
end

# секция books: meta/history + темп/ETA по логу
func show_books(ru, target)
    let bdir = "kokan/weights/neiromantik-books"
    let mpath = strcat(bdir, "/best/meta.txt")
    let bmeta = "-"
    if exec(strcat("test -f ", mpath)) == 0
        let bmeta = read_text(mpath)
    end
    print "--- books: best/meta.txt ---"
    if streq(bmeta, "-") == 1
        if ru == 1
            print "meta.txt: нет"
        else
            print "meta.txt: missing"
        end
    else
        if ru == 1
            print "эпоха (epoch_run):", meta_get(bmeta, "epoch_run"), "| best_epoch:", meta_get(bmeta, "best_epoch")
            print "val_loss:", meta_get(bmeta, "val_loss"), "| ppl:", meta_get(bmeta, "ppl"), "| val_acc:", meta_get(bmeta, "val_acc")
            print "D:", meta_get(bmeta, "D"), "Dff:", meta_get(bmeta, "Dff"), "T:", meta_get(bmeta, "T"), "V:", meta_get(bmeta, "V")
            print "окна train/val:", meta_get(bmeta, "train_windows"), "/", meta_get(bmeta, "val_windows")
        else
            print "epoch (epoch_run):", meta_get(bmeta, "epoch_run"), "| best_epoch:", meta_get(bmeta, "best_epoch")
            print "val_loss:", meta_get(bmeta, "val_loss"), "| ppl:", meta_get(bmeta, "ppl"), "| val_acc:", meta_get(bmeta, "val_acc")
            print "D:", meta_get(bmeta, "D"), "Dff:", meta_get(bmeta, "Dff"), "T:", meta_get(bmeta, "T"), "V:", meta_get(bmeta, "V")
            print "windows train/val:", meta_get(bmeta, "train_windows"), "/", meta_get(bmeta, "val_windows")
        end
    end

    # хвосты history/лога (агент-1, коммит 4415b1c) — сырые строки улучшений
    if exec(strcat("test -f ", strcat(bdir, "/history.txt"))) == 0
        if ru == 1
            print "history (хвост):"
        else
            print "history (tail):"
        end
        exec(strcat("tail -n 3 ", strcat(bdir, "/history.txt")))
    end
    if exec("test -f /tmp/opencode/nano_books_long.log") == 0
        if ru == 1
            print "лог обучения (хвост):"
        else
            print "train log (tail):"
        end
        exec("tail -n 4 /tmp/opencode/nano_books_long.log")
    end

    # активные процессы обучения (полезно в watch)
    if ru == 1
        print "процессы train.nr (ps):"
    else
        print "train.nr processes (ps):"
    end
    exec("ps -eo pid,etime,pcpu,pmem,args --no-headers | grep '[n]i .*train.nr' | head -3 || echo '-'")

    let logp = "/tmp/opencode/nano_books_long.log"
    if exec(strcat("test -f ", logp)) != 0
        if ru == 1
            print "лог обучения: нет (", logp, ")"
        else
            print "train log: missing (", logp, ")"
        end
        return 0
    end

    let log = read_text(logp)
    # начало текущего прогона: последний resume-маркер или chunk-заголовок
    let start = last_pos(log, "=== chunk")
    let hr = last_pos(log, "previous epochs=")
    if hr > start
        let start = hr
    end
    if start < 0
        if ru == 1
            print "лог: начало прогона не найдено"
        else
            print "log: run start not found"
        end
        return 0
    end
    let rest = substr(log, start, slen(log) - start)
    let ep = last_pos(rest, "improved: epoch ")
    let epochs = 0
    if ep >= 0
        let nums = substr(rest, ep + 16, slen(rest) - ep - 16)
        let sp = strfind(nums, " ")
        if sp >= 0
            let nums = substr(nums, 0, sp)
        end
        let epochs = tonum(nums)
    end
    # elapsed — время жизни процесса обучения: у resume-блоков в логе нет
    # таймстампов, chunk-заголовок может быть от убитого прогона.
    # Паттерн с [t] — чтобы pgrep не матчился на собственный shell.
    let pid = 0
    exec("pgrep -o -f 'train.nr kokan/data.books.tx[t]' > /tmp/neiro_ui_books.pid 2>/dev/null")
    if exec("test -s /tmp/neiro_ui_books.pid") == 0
        let pid = tonum(trim_nl(read_text("/tmp/neiro_ui_books.pid")))
    end
    let elapsed = 0
    if pid > 0
        if exec(strcat("ps -o etimes= -p ", strcat(itos(pid), " > /tmp/neiro_ui_books.et 2>/dev/null"))) == 0
            let elapsed = tonum(trim_nl(read_text("/tmp/neiro_ui_books.et")))
        end
    end
    if elapsed <= 0
        if ru == 1
            print "процесс обучения не найден — темп/ETA недоступны (последняя improved-эпоха:", epochs, ")"
        else
            print "train process not found — rate/ETA unavailable (last improved epoch:", epochs, ")"
        end
        return 0
    end
    if epochs < 1
        if ru == 1
            print "темп: ещё нет improved-эпох в текущем прогоне (процесс живёт", itos(elapsed), "с)"
        else
            print "rate: no improved epochs yet (process alive", itos(elapsed), "s)"
        end
        return 0
    end
    let rate = elapsed / epochs
    if ru == 1
        print "темп: ~", itos(floor(rate)), "с/эпоха (по", epochs, "improved, оценка сверху)"
    else
        print "rate: ~", itos(floor(rate)), "s/epoch (by", epochs, "improved, upper bound)"
    end
    if target > epochs
        let eta_min = rate * (target - epochs) / 60
        if ru == 1
            print "ETA до", target, "эпох: ~", itos(floor(eta_min)), "мин (оценка)"
        else
            print "ETA to", target, "epochs: ~", itos(floor(eta_min)), "min (estimate)"
        end
    end
    return 0
end

func show_ui(ru, mode, target)
    if ru == 1
        print "neiro ui"
        print "версия:", version()
        print "язык:", lang()
        print "ядра (ncpu):", ncpu()
        print "cpuinfo:", cpuinfo()
        print "лучшая val_loss (neiromantik-max/best):", first_line("kokan/weights/neiromantik-max/best/metric.txt")
        print "лучшая val_loss (neiromantik-books/best):", first_line("kokan/weights/neiromantik-books/best/metric.txt")
        print "реестр прогрессии: kokan/weights/progression.txt"
        print "режим:", mode
    else
        print "neiro ui"
        print "version:", version()
        print "lang:", lang()
        print "cores (ncpu):", ncpu()
        print "cpuinfo:", cpuinfo()
        print "best val_loss (neiromantik-max/best):", first_line("kokan/weights/neiromantik-max/best/metric.txt")
        print "best val_loss (neiromantik-books/best):", first_line("kokan/weights/neiromantik-books/best/metric.txt")
        print "progression: kokan/weights/progression.txt"
        print "mode:", mode
    end

    show_books(ru, target)

    let prc = exec("test -f kokan/weights/progression.txt")
    if prc == 0
        print "--- progression (tail) ---"
        exec("tail -n 5 kokan/weights/progression.txt")
    else
        if ru == 1
            print "progression.txt: нет"
        else
            print "progression.txt: missing"
        end
    end

    print "--- loadavg ---"
    exec("cat /proc/loadavg 2>/dev/null || echo '-'")
end

let ui_lang = lang()
if argc() >= 1
    let ui_lang = arg(0)
end
let mode = "once"
if argc() >= 2
    let mode = arg(1)
end
let target = 0
if argc() >= 3
    let target = tonum(arg(2))
end

let ru = 0
if streq(ui_lang, "ru") == 1
    let ru = 1
end

if streq(mode, "watch") == 1
    let esc = chr(27)
    let clear = strcat(esc, "[2J")
    let home = strcat(esc, "[H")
    let cls = strcat(clear, home)
    while 1
        print cls
        show_ui(ru, mode, target)
        if ru == 1
            print "(Ctrl+C для выхода)"
        else
            print "(Ctrl+C to exit)"
        end
        exec("sleep 1")
    end
else
    show_ui(ru, mode, target)
end
