# llm_patch.nr — запрос к локальной LLM (Ollama) на патч исходников neiro.
# Замена tools/llm_patch.py (промт 2026-11-17: без Python).
# Usage: ni tools/llm_patch.nr "задача" <build_dir>
# Пишет <build_dir>/llm_raw.txt и <build_dir>/proposal.patch (unified diff, -p1).
# Коды: 0 — запрос выполнен (патч может отсутствовать); 1 — аргументы;
#       2 — Ollama недоступна.
# Env: NEIRO_MODEL (qwen2.5-coder), NEIRO_OLLAMA (http://localhost:11434).
# Ограничение: http_post без таймаута; ответ читается до 1 МБ (FILEBUFSZ).

func qs(x)
    return strcat(chr(34), strcat(x, chr(34)))
end

func trim(s)
    let n = slen(s)
    while n > 0
        let c = schr(s, 0)
        if c != 32
            if c != 10
                if c != 13
                    if c != 9
                        break
                    end
                end
            end
        end
        let s = substr(s, 1, n - 1)
        let n = slen(s)
    end
    while n > 0
        let c = schr(s, n - 1)
        if c != 32
            if c != 10
                if c != 13
                    if c != 9
                        break
                    end
                end
            end
        end
        let s = substr(s, 0, n - 1)
        let n = slen(s)
    end
    return s
end

func read_or_empty(path)
    if exec(strcat("test -f ", path)) != 0
        return ""
    end
    return read_text(path)
end

if argc() < 2
    print "usage: ni tools/llm_patch.nr TASK BUILD_DIR"
    exit(1)
end
let task = arg(0)
let build = arg(1)
let nl = chr(10)

let model = env("NEIRO_MODEL")
if slen(model) == 0
    let model = "qwen2.5-coder"
end
let url = env("NEIRO_OLLAMA")
if slen(url) == 0
    let url = "http://localhost:11434"
end
let p = strfind(url, "://")
if p >= 0
    let url = substr(url, p + 3, slen(url) - p - 3)
end
let p = strfind(url, "/")
if p >= 0
    let url = substr(url, 0, p)
end
let host = url
let port = 11434
let p = strfind(url, ":")
if p >= 0
    let host = substr(url, 0, p)
    let port = tonum(substr(url, p + 1, slen(url) - p - 1))
end

let prompt = "Ты — компилятор-ассистент языка neiro (NASM x86-64, без libc)."
let prompt = strcat(prompt, strcat(nl, "Верни ТОЛЬКО unified diff (git/patch -p1) для файлов проекта."))
let prompt = strcat(prompt, strcat(nl, "Не меняй публичный синтаксис без необходимости. Соблюдай соглашения asm:"))
let prompt = strcat(prompt, strcat(nl, "сохраняй rbx/r12-r15, не используй libc, ошибки через die_lin."))
let prompt = strcat(prompt, strcat(nl, "Если изменение рискованное — верни пустой ответ."))
let prompt = strcat(prompt, strcat(strcat(nl, nl), "ЗАДАЧА: "))
let prompt = strcat(prompt, strcat(task, nl))
let prompt = strcat(prompt, strcat(nl, "=== doc/spec.md ==="))
let spec = read_or_empty(strcat(build, "/doc/spec.md"))
if slen(spec) > 20000
    let spec = substr(spec, 0, 20000)
end
let prompt = strcat(prompt, strcat(nl, spec))

# список asm-файлов: ls во временный файл (exec не захватывает stdout)
let listpath = "/tmp/neiro_llm_asm_list.txt"
exec(strcat("ls ", strcat(build, strcat("/asm/*.asm > ", strcat(listpath, " 2>/dev/null")))))
let listing = read_or_empty(listpath)
let pos = 0
while pos < slen(listing)
    let rest = substr(listing, pos, slen(listing) - pos)
    let e = strfind(rest, nl)
    let path = ""
    if e < 0
        let path = trim(rest)
        let pos = slen(listing)
    else
        let path = trim(substr(rest, 0, e))
        let pos = pos + e + 1
    end
    if slen(path) > 0
        let prompt = strcat(prompt, strcat(strcat(nl, "=== "), strcat(path, " ===")))
        let prompt = strcat(prompt, strcat(nl, read_or_empty(path)))
    end
end
let prompt = strcat(prompt, strcat(strcat(nl, "=== Makefile ==="), nl))
let prompt = strcat(prompt, read_or_empty(strcat(build, "/Makefile")))

let body = strcat("{", strcat(qs("model"), ": "))
let body = strcat(body, strcat(qs(json_escape(model)), ", "))
let body = strcat(body, strcat(qs("prompt"), ": "))
let body = strcat(body, strcat(qs(json_escape(prompt)), ", "))
let body = strcat(body, strcat(qs("stream"), ": false, "))
let body = strcat(body, strcat(qs("options"), ": {"))
let body = strcat(body, strcat(qs("temperature"), ": 0.2}}"))

let resp = http_post(host, port, "/api/generate", body)
if slen(resp) == 0
    print "[llm] Ollama недоступна (", url, "). Запусти: ollama serve"
    exit(2)
end
let answer = json_get(resp, "response")
write_text(strcat(build, "/llm_raw.txt"), answer)

# извлечение патча: ```diff/patch ... ``` либо сырой diff от строки "--- "
let patch = ""
let fence = "```"
let f = strfind(answer, fence)
if f >= 0
    let rest = substr(answer, f + 3, slen(answer) - f - 3)
    let e = strfind(rest, nl)
    if e >= 0
        let rest = substr(rest, e + 1, slen(rest) - e - 1)
        let e2 = strfind(rest, fence)
        if e2 >= 0
            let patch = substr(rest, 0, e2)
        end
    end
end
let patch = trim(patch)
if slen(patch) == 0
    if strfind(answer, "--- ") == 0
        let patch = trim(answer)
    else
        let p = strfind(answer, strcat(nl, "--- "))
        if p >= 0
            let patch = trim(substr(answer, p + 1, slen(answer) - p - 1))
        end
    end
end
if slen(patch) > 0
    let patch = strcat(patch, nl)
    write_text(strcat(build, "/proposal.patch"), patch)
    print "[llm] патч сохранён: ", build, "/proposal.patch"
else
    print "[llm] патч не найден в ответе"
end
exit(0)