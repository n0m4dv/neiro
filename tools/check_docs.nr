# tools/check_docs.nr — проверка целостности документации (DOCS v2)
# Использование: ./ni tools/check_docs.nr [root] [--record]
#   root по умолчанию "."; --record — записать текущий набор принятых
#   битых ссылок в doc/docs_known_broken.txt (ratchet-базлайн) и выйти 0.
# Коды: 0 = зелёный; 1 = НОВЫЕ расхождения (прекоммит-гейт); 2 = ошибка среды.
# Спецификация: doc/docs_spec_v2.md. Проверяет:
#   1) backtick-пути в *.md существуют (kokan/ — живые данные, не FAIL;
#      пути из doc/docs_known_broken.txt — принятая история, не FAIL);
#   2) канонические доки на месте;
#   3) архивы doc/start-archive-*.md несут баннер «Исторический снапшот»;
#   4) каждый tools/*.nr упомянут хотя бы в одном md (синхронизация кода и доков).
# Кандидат в путь: токен между '`', содержит '/', первый сегмент ∈ TOPDIRS
# (строгий whitelist), либо имя ∈ ROOTFILES. Абсолютные пути и фрагменты
# (all214/..., /tmp/...) не проверяются — вне структуры репозитория.
# Грабли языка (проверено 17.12): литерал "\n" — два символа (нужен chr(10));
# глобальные let НЕ видны внутри функций (всё параметрами); голый вызов
# функции в условии if — «неизвестное имя» (присваивать в let, сравнивать).

let root = "."
let record = 0
if argc() > 0
    if streq(arg(0), "--record")
        let record = 1
    else
        let root = arg(0)
    end
end
if argc() > 1
    if streq(arg(1), "--record")
        let record = 1
    end
end
let NL = chr(10)

let MDLIST = "/tmp/opencode/check_docs_md_list.txt"
let TOOLLIST = "/tmp/opencode/check_docs_tools_list.txt"
let KNOWNFILE = "doc/docs_known_broken.txt"
let find_md_cmd = strcat("find ", root)
let find_md_cmd = strcat(find_md_cmd, " -name '*.md' -not -path '*/.git/*' -not -path '*/kokan/*' -not -path '*/Qwen4/*' -not -path '*/tochka_sborki/*' -not -path '*/.opencode/*' -not -path '*/__pycache__/*' > ")
let find_md_cmd = strcat(find_md_cmd, MDLIST)
let rc1 = exec(find_md_cmd)
if rc1 != 0
    print "ERROR: find md rc=", rc1
    exit(2)
end
let find_tools_cmd = strcat("find ", root)
let find_tools_cmd = strcat(find_tools_cmd, "/tools -maxdepth 1 -name '*.nr' > ")
let find_tools_cmd = strcat(find_tools_cmd, TOOLLIST)
let rc2 = exec(find_tools_cmd)
if rc2 != 0
    print "ERROR: find tools rc=", rc2
    exit(2)
end

func norm(p)
    if slen(p) > 2
        if streq(substr(p, 0, 2), "./")
            return substr(p, 2, slen(p) - 2)
        end
    end
    return p
end

func charset_ok(t)
    let n = slen(t)
    let i = 0
    while i < n
        let c = schr(t, i)
        let ok = 0
        if c >= 48
            if c <= 57
                let ok = 1
            end
        end
        if c >= 65
            if c <= 90
                let ok = 1
            end
        end
        if c >= 97
            if c <= 122
                let ok = 1
            end
        end
        if c == 95
            let ok = 1
        end
        if c == 46
            let ok = 1
        end
        if c == 47
            let ok = 1
        end
        if c == 45
            let ok = 1
        end
        if ok == 0
            return 0
        end
        let i = i + 1
    end
    return 1
end

# множество с разделителем '|': "|a|b|c|"
func in_set(s, set)
    let needle = strcat("|", s)
    let needle = strcat(needle, "|")
    return strfind(set, needle) != -1
end

let TOPDIRS = "|tools|doc|examples|models|neiro_plan|plan|kokan|self|asm|"
let ROOTFILES = "|promt.txt|start.md|STRUCTURE.md|AGENTS.md|Makefile|LICENSE|NOTICE|README.md|docs.md|"

func is_candidate(tok, topdirs, rootfiles)
    if slen(tok) > 2
        if streq(substr(tok, 0, 2), "./")
            let tok = substr(tok, 2, slen(tok) - 2)
        end
    end
    if slen(tok) < 3
        return 0
    end
    if charset_ok(tok) == 0
        return 0
    end
    let sl = strfind(tok, "/")
    if sl == 0
        return 0
    end
    if sl == -1
        let hit_root = in_set(tok, rootfiles)
        return hit_root
    end
    let hit_dir = in_set(substr(tok, 0, sl), topdirs)
    return hit_dir
end

# --- Known-broken (ratchet-базлайн) ---
let known = ""
let kcmd = strcat("test -e '", KNOWNFILE)
let kcmd = strcat(kcmd, "'")
if exec(kcmd) == 0
    let known = read_text(KNOWNFILE)
end

# --- обход md-файлов ---
let md_raw = read_text(MDLIST)
let pos = 0
let nmd = 0
let ntok = 0
let nmiss = 0
let nknown = 0
let nkokan = 0
let narch_bad = 0
let all_md = ""
let checked = NL
let seen_broken = NL
while pos < slen(md_raw)
    let nl = strfind(substr(md_raw, pos, slen(md_raw) - pos), NL)
    let line = ""
    if nl == -1
        let line = substr(md_raw, pos, slen(md_raw) - pos)
        let pos = slen(md_raw)
    else
        let line = substr(md_raw, pos, nl)
        let pos = pos + nl + 1
    end
    if slen(line) > 1
        let nmd = nmd + 1
        let path = norm(line)
        let text = read_text(line)
        let all_md = strcat(all_md, text)
        # баннер архива
        if strfind(path, "start-archive") != -1
            if strfind(text, "Исторический снапшот") == -1
                let narch_bad = narch_bad + 1
                print "ARCHIVE-BAD (нет баннера): ", path
            end
        end
        # backtick-токены
        let cp = codepoints(text)
        let n = slen(text)
        let i = 0
        while i < n
            if at(cp, i, 0) == 96
                let j = i + 1
                while j < n
                    if at(cp, j, 0) == 96
                        break
                    end
                    let j = j + 1
                end
                if j < n
                    let tok = substr(text, i + 1, j - i - 1)
                    if slen(tok) > 1
                        if is_candidate(tok, TOPDIRS, ROOTFILES) == 1
                            let ntok = ntok + 1
                            let cneed = strcat(NL, tok)
                            let cneed = strcat(cneed, NL)
                            if strfind(checked, cneed) == -1
                                let checked = strcat(checked, tok)
                                let checked = strcat(checked, NL)
                                let tcmd = strcat("test -e '", tok)
                                let tcmd = strcat(tcmd, "'")
                                let rc = exec(tcmd)
                                if rc != 0
                                    if strfind(tok, "kokan/") != -1
                                        let nkokan = nkokan + 1
                                    else
                                        if streq(tok, KNOWNFILE)
                                            let nself = 1
                                        else
                                            let seen_broken = strcat(seen_broken, tok)
                                            let seen_broken = strcat(seen_broken, NL)
                                            let kneed = strcat(NL, tok)
                                            let kneed = strcat(kneed, NL)
                                            if strfind(known, kneed) != -1
                                                let nknown = nknown + 1
                                            else
                                                let nmiss = nmiss + 1
                                                print "NEW-BROKEN: ", tok, " (в ", path, ")"
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                    let i = j + 1
                else
                    break
                end
            else
                let i = i + 1
            end
        end
    end
end

# --- record: записать принятый набор битых ---
if record == 1
    let outf = fopen(KNOWNFILE)
    if outf == -1
        print "ERROR: cannot write ", KNOWNFILE
        exit(2)
    end
    fputs(outf, "# doc/docs_known_broken.txt — принятые исторические битые ссылки")
    fputs(outf, NL)
    fputs(outf, "# (ratchet-базлайн DOCS v2; обновлять через tools/check_docs.nr --record)")
    fputs(outf, NL)
    fputs(outf, seen_broken)
    fclose(outf)
    print "RECORDED: ", KNOWNFILE
    exit(0)
end

# --- устаревшие записи базлайна (ссылка починена/исчезла) ---
let nstale = 0
let kpos = 0
while kpos < slen(known)
    let knl = strfind(substr(known, kpos, slen(known) - kpos), NL)
    let kline = ""
    if knl == -1
        let kline = substr(known, kpos, slen(known) - kpos)
        let kpos = slen(known)
    else
        let kline = substr(known, kpos, knl)
        let kpos = kpos + knl + 1
    end
    if slen(kline) > 2
        if streq(substr(kline, 0, 1), "#")
            let nstale = nstale + 0
        else
            let sneed = strcat(NL, kline)
            let sneed = strcat(sneed, NL)
            if strfind(seen_broken, sneed) == -1
                let nstale = nstale + 1
                print "STALE-BASELINE (можно удалить): ", kline
            end
        end
    end
end

# --- канонические доки ---
let CANON = "|doc/spec.md|doc/neiro_lang_ref.md|doc/tools_reference.md|doc/docs_spec_v2.md|STRUCTURE.md|start.md|AGENTS.md|neiro_plan/MANIFEST.yaml|neiro_plan/01_mission_rules.md|neiro_plan/02_architecture_map.md|neiro_plan/04_decisions_log.md|neiro_plan/05_reproducibility.md|neiro_plan/06_current_state.md|"
let ncanon_bad = 0
let cpos = 0
while cpos < slen(CANON)
    let cnl = strfind(substr(CANON, cpos, slen(CANON) - cpos), "|")
    let cpath = ""
    if cnl == -1
        let cpath = substr(CANON, cpos, slen(CANON) - cpos)
        let cpos = slen(CANON)
    else
        let cpath = substr(CANON, cpos, cnl)
        let cpos = cpos + cnl + 1
    end
    if slen(cpath) > 1
        let ccmd = strcat("test -e '", cpath)
        let ccmd = strcat(ccmd, "'")
        if exec(ccmd) != 0
            let ncanon_bad = ncanon_bad + 1
            print "CANON-MISSING: ", cpath
        end
    end
end

# --- покрытие: каждый tools/*.nr упомянут в md ---
let ntools = 0
let nunref = 0
let t_raw = read_text(TOOLLIST)
let tpos = 0
while tpos < slen(t_raw)
    let tnl = strfind(substr(t_raw, tpos, slen(t_raw) - tpos), NL)
    let tline = ""
    if tnl == -1
        let tline = substr(t_raw, tpos, slen(t_raw) - tpos)
        let tpos = slen(t_raw)
    else
        let tline = substr(t_raw, tpos, tnl)
        let tpos = tpos + tnl + 1
    end
    if slen(tline) > 1
        let tp = norm(tline)
        let ntools = ntools + 1
        # цитируется полный путь ИЛИ голое имя (tools/ плоский, имена уникальны)
        let slash = strfind(tp, "/")
        let tbase = substr(tp, slash + 1, slen(tp) - slash - 1)
        if strfind(all_md, tp) == -1
            if strfind(all_md, tbase) == -1
                let nunref = nunref + 1
                print "UNREFERENCED (код без доки): ", tp
            end
        end
    end
end

print "--- DOCS v2 check ---"
print "md-файлов: ", nmd, "  backtick-кандидатов: ", ntok
print "новых битых: ", nmiss
print "принятых битых (базлайн): ", nknown
print "kokan-отсутствий (инфо): ", nkokan
print "архивов без баннера: ", narch_bad
print "канонических отсутствий: ", ncanon_bad
print "устаревших в базлайне: ", nstale
print "tools/*.nr: ", ntools, "  unreferenced: ", nunref
let fail = 0
if nmiss > 0
    let fail = 1
end
if narch_bad > 0
    let fail = 1
end
if ncanon_bad > 0
    let fail = 1
end
if nunref > 0
    let fail = 1
end
if fail == 0
    print "DOCS-CHECK OK"
    exit(0)
end
exit(1)