# emanations.nr — мост neiro <-> локальная LLM (Ollama) на чистом neiro.
# Замена python-блока в tools/emanations.sh (промт 2026-11-17: без Python).
# Usage: ni tools/emanations.nr "задача словами"
# Env: NEIRO_MODEL  (по умолчанию qwen2.5-coder)
#      NEIRO_OLLAMA (по умолчанию http://localhost:11434)
# Коды: 0 — ответ получен; 1 — нет задачи; 2 — Ollama недоступна.
# Ограничение: http_post без таймаута (блокирует до ответа/EOF), ответ
# читается до 1 МБ (FILEBUFSZ).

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

let task = ""
if argc() >= 1
    let task = arg(0)
end
if slen(task) == 0
    print "usage: ni tools/emanations.nr <задача словами>"
    exit(1)
end

let model = env("NEIRO_MODEL")
if slen(model) == 0
    let model = "qwen2.5-coder"
end
let url = env("NEIRO_OLLAMA")
if slen(url) == 0
    let url = "http://localhost:11434"
end
# схема -> host[:port]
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

let spec = ""
if exec("test -f doc/spec.md") == 0
    let spec = read_text("doc/spec.md")
end
if slen(spec) > 12000
    let spec = substr(spec, 0, 12000)
end

let nl = chr(10)
let prompt = "Ты — интерфейс emanations языка neiro. По задаче пользователя верни короткий рабочий каркас программы на neiro (только код, без лишних слов)."
let prompt = strcat(prompt, strcat(nl, "Спецификация языка:"))
let prompt = strcat(prompt, strcat(nl, spec))
let prompt = strcat(prompt, strcat(strcat(nl, nl), "Задача: "))
let prompt = strcat(prompt, strcat(task, nl))

let body = strcat("{", strcat(qs("model"), ": "))
let body = strcat(body, strcat(qs(json_escape(model)), ", "))
let body = strcat(body, strcat(qs("prompt"), ": "))
let body = strcat(body, strcat(qs(json_escape(prompt)), ", "))
let body = strcat(body, strcat(qs("stream"), ": false, "))
let body = strcat(body, strcat(qs("options"), ": {"))
let body = strcat(body, strcat(qs("temperature"), ": 0.3}}"))

let resp = http_post(host, port, "/api/generate", body)
if slen(resp) == 0
    print "[emanations] Ollama недоступна: ", url
    print "[emanations] запусти: ollama serve && ollama pull ", model
    exit(2)
end
let answer = trim(json_get(resp, "response"))
print "--- ответ локальной LLM (", model, ") ---"
print answer
exit(0)