# neiro_probe.nr — проверяет Ollama-совместимый сервер neiromantik (tools/neiro_serve.nr).
# Чистый neiro: tcp_connect/tcp_send/tcp_recv для GET и http_post для POST.
# Usage: ./ni tools/neiro_probe.nr [port]   (по умолчанию 11435)
# Печатает "NEIRO API OK" при успехе; при провале — ASSERT FAIL + rc!=0.

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL: ", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func q(s)
    return strcat(chr(34), strcat(s, chr(34)))
end

func get(port, path)
    let fd = tcp_connect("127.0.0.1", port)
    assert(fd >= 0, "tcp_connect")
    let cr = chr(13)
    let lf = chr(10)
    let r = strcat("GET ", path)
    let r = strcat(r, " HTTP/1.1")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Host: 127.0.0.1")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Connection: close")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    tcp_send(fd, r)
    let resp = tcp_recv(fd, 65536)
    tcp_close(fd)
    return resp
end

let port = 11435
if argc() >= 1
    let port = tonum(arg(0))
end

# GET /api/tags и /api/version
let tags = get(port, "/api/tags")
assert(strfind(tags, "models") >= 0, "tags: models")
assert(strfind(tags, "neiromantik") >= 0, "tags: model name")
let ver = get(port, "/api/version")
# 0.7.0.7: сверяем с версией рантайма, который запускает пробник (serve
# репортит свою version() динамически) — расхождение = старый serve, FAIL.
assert(strfind(ver, strcat(version(), "-neiromantik")) >= 0, "version")

# Текущая модель видна через API (веб-чат показывает её в шапке).
let cur = get(port, "/api/current")
assert(strfind(cur, strcat(q("model"), ": ")) >= 0, "current: model field")
assert(strfind(cur, strcat(q("path"), ": ")) >= 0, "current: path field")
assert(strfind(cur, q("kokan/weights/neiromantik-1/best")) >= 0, "current: path value")

# Список моделей для выпадающего списка веб-чата.
let mods = get(port, "/api/models")
assert(strfind(mods, q("models")) >= 0, "models: field")
assert(strfind(mods, q("kokan/weights/neiromantik-1/best")) >= 0, "models: canonical path")

# POST /api/select — смена модели во время работы сервера (без перезапуска).
let sbody = strcat(q("path"), strcat(": ", q("kokan/weights/neiromantik-1/best")))
let sel = http_post("127.0.0.1", port, "/api/select", sbody)
assert(strfind(sel, q("ok")) >= 0, "select: ok")
let cur2 = get(port, "/api/current")
assert(strfind(cur2, q("kokan/weights/neiromantik-1/best")) >= 0, "select: path applied")

# POST /api/generate с кириллицей: регрессия slen/blen в Content-Length
let body = strcat(q("model"), strcat(": ", q("neiromantik")))
let body = strcat(body, strcat(", ", strcat(q("prompt"), strcat(": ", q("Привет")))))
let body = strcat(body, strcat(", ", strcat(q("stream"), ": false")))
let body = strcat(body, strcat(", ", strcat(q("num_predict"), ": 4")))
let gen = http_post("127.0.0.1", port, "/api/generate", body)
assert(strfind(gen, "HTTP/1.1 200 OK") >= 0, "generate: HTTP 200")
assert(strfind(gen, strcat(q("response"), ": ")) >= 0, "generate: response field")
assert(strfind(gen, strcat(q("done"), ": true")) >= 0, "generate: done=true")

# Регрессия JSON-парсера: запятая внутри строки не должна обрезать промпт.
let gbody = strcat(q("model"), strcat(": ", q("neiromantik")))
let gbody = strcat(gbody, strcat(", ", strcat(q("prompt"), strcat(": ", q("gcd(12,18)=")))))
let gbody = strcat(gbody, strcat(", ", strcat(q("stream"), ": false")))
let gbody = strcat(gbody, strcat(", ", strcat(q("num_predict"), ": 4")))
let gresp = http_post("127.0.0.1", port, "/api/generate", gbody)
let want6 = strcat(q("response"), strcat(": ", strcat(chr(34), "6")))
assert(strfind(gresp, want6) >= 0, "generate: gcd comma prompt")

# Регрессия: восклицательный знак в обычной реплике не должен уходить в
# факториал (было «Пока!» -> «1», потому что tonum("Пока") = 0 давал 0! = 1).
let fbody = strcat(q("model"), strcat(": ", q("neiromantik")))
let fbody = strcat(fbody, strcat(", ", strcat(q("prompt"), strcat(": ", q("Пока!")))))
let fbody = strcat(fbody, strcat(", ", strcat(q("stream"), ": false")))
let fbody = strcat(fbody, strcat(", ", strcat(q("num_predict"), ": 8")))
let fresp = http_post("127.0.0.1", port, "/api/generate", fbody)
let badfact = strcat(q("response"), strcat(": ", strcat(chr(34), "1")))
assert(strfind(fresp, badfact) < 0, "generate: '!' not factorial")

# Регрессия языкового tool: перевод через русский/английский префиксы.
let tbody = strcat(q("model"), strcat(": ", q("neiromantik")))
let tbody = strcat(tbody, strcat(", ", strcat(q("prompt"), strcat(": ", q("Переведи на английский: Привет!")))))
let tbody = strcat(tbody, strcat(", ", strcat(q("stream"), ": false")))
let tbody = strcat(tbody, strcat(", ", strcat(q("num_predict"), ": 8")))
let tresp = http_post("127.0.0.1", port, "/api/generate", tbody)
let want_hello = strcat(q("response"), strcat(": ", strcat(chr(34), "Hello!")))
assert(strfind(tresp, want_hello) >= 0, "generate: ru->en tool")

# Регрессия language tool: короткий вопрос по bash без загрузки весов.
let lbody = strcat(q("model"), strcat(": ", q("neiromantik")))
let lbody = strcat(lbody, strcat(", ", strcat(q("prompt"), strcat(": ", q("bash: что делает set -u?")))))
let lbody = strcat(lbody, strcat(", ", strcat(q("stream"), ": false")))
let lbody = strcat(lbody, strcat(", ", strcat(q("num_predict"), ": 8")))
let lresp = http_post("127.0.0.1", port, "/api/generate", lbody)
let want_lang = strcat(q("response"), strcat(": ", strcat(chr(34), " Ошибка при пустой или не заданной переменной.")))
assert(strfind(lresp, want_lang) >= 0, "generate: language tool")

# Регрессия сложного русского диалога: adv_solve из dialog_advanced.core.txt.
let abody = strcat(q("model"), strcat(": ", q("neiromantik")))
let abody = strcat(abody, strcat(", ", strcat(q("prompt"), strcat(": ", q("Что значит жить хорошо?")))))
let abody = strcat(abody, strcat(", ", strcat(q("stream"), ": false")))
let abody = strcat(abody, strcat(", ", strcat(q("num_predict"), ": 16")))
let aresp = http_post("127.0.0.1", port, "/api/generate", abody)
let want_adv = strcat(q("response"), strcat(": ", strcat(chr(34), " Жить хорошо значит поступать по совести и искать смысл.")))
assert(strfind(aresp, want_adv) >= 0, "generate: advanced dialog tool")

# POST /api/chat
let cbody = strcat(q("model"), strcat(": ", q("neiromantik")))
let cbody = strcat(cbody, strcat(", ", strcat(q("stream"), ": false")))
let cbody = strcat(cbody, strcat(", ", strcat(q("messages"), strcat(": [", strcat("{", strcat(q("role"), strcat(": ", q("user"))))))))
let cbody = strcat(cbody, strcat(", ", strcat(q("content"), strcat(": ", q("Привет")))))
let cbody = strcat(cbody, "}]}")
let chat = http_post("127.0.0.1", port, "/api/chat", cbody)
assert(strfind(chat, strcat(q("message"), ": {")) >= 0, "chat: message")
assert(strfind(chat, strcat(strcat(q("role"), ": "), q("assistant"))) >= 0, "chat: assistant role")
assert(strfind(chat, strcat(q("done"), ": true")) >= 0, "chat: done=true")

print "NEIRO API OK"
