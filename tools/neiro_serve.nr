# neiro_serve.nr — Ollama-совместимый сервер для СВОЕЙ модели neiromantik.
# Это обратное направление моста: не neiro -> внешняя LLM (emanations.nr),
# а внешние клиенты (ollama, open-webui, curl) -> наша LLM через Ollama API.
# Чистый neiro: нативные tcp_listen/tcp_accept/tcp_recv/tcp_send + JSON-builtin'ы,
# без Python и без зависимостей. Генерация — через tools/generate_auto.sh,
# который выбирает generate.nr или generate_v2.nr по типу выбранных весов.
#
# Usage:
#   NEIROMANTIK_MODEL_DIR=kokan/weights/neiromantik-v0.11/best \
#     ./ni tools/neiro_serve.nr [port]
# Env:
#   NEIROMANTIK_MODEL_DIR — каталог с vocab.txt + *.nrw (по умолчанию chat/best)
#   NEIRO_NI              — путь к интерпретатору (по умолчанию ./ni)
#   NEIRO_OLLAMA_MODEL    — имя модели в /api/tags (по умолчанию neiromantik)
#   NEIROMANTIK_STEPS      — число шагов генерации (по умолчанию 80)
#   NEIROMANTIK_TEMP       — температура (по умолчанию 0.8)
#   NEIROMANTIK_TOP_K      — top_k (по умолчанию 16)
#   NEIROMANTIK_TOP_P      — top_p (по умолчанию 0.9)
#   NEIROMANTIK_SEED       — seed (по умолчанию 42)
#   NEIRO_OLLAMA_PORT     — порт, если аргумент не задан (по умолчанию 11434)
#
# Маршруты: GET / (веб-чат), GET /api/tags, GET /api/version, GET /api/current,
# GET /api/models, POST /api/select (смена модели без перезапуска),
# POST /api/generate, POST /api/chat.
# Один запрос на соединение, только loopback IPv4, synchronous generate.
# stream:true принимается, но ответ всё равно один JSON (as bool done=true).

func q(s)
    return strcat(chr(34), strcat(s, chr(34)))
end

# shell-кавычки с помощью одинарных кавычек: ' -> '\''
func shq(s)
    let out = "'"
    let i = 0
    let n = slen(s)
    while i < n
        let c = schr(s, i)
        if c == 39
            let out = strcat(out, strcat(chr(39), strcat(chr(92), strcat(chr(39), chr(39)))))
        else
            let out = strcat(out, chr(c))
        end
        let i = i + 1
    end
    return strcat(out, "'")
end

# снять кавычки/пробелы и декодировать простейшие JSON-escape
func jstr(raw)
    let s = ""
    let i = 0
    let n = slen(raw)
    if n > 0
        if schr(raw, 0) == 34
            let i = 1
            while i < n
                let c = schr(raw, i)
                if c == 34
                    break
                end
                if c == 92
                    let i = i + 1
                    let e = schr(raw, i)
                    if e == 110
                        let s = strcat(s, chr(10))
                    else
                        if e == 116
                            let s = strcat(s, chr(9))
                        else
                            if e == 114
                                let s = strcat(s, chr(13))
                            else
                                let s = strcat(s, chr(e))
                            end
                        end
                    end
                else
                    let s = strcat(s, chr(c))
                end
                let i = i + 1
            end
            return s
        end
    end
    return raw
end

# последнее вхождение "key": -> сырое значение (строка или число)
func jraw(s, key)
    let needle = strcat(q(key), ":")
    let p = 0
    let found = -1
    while 1
        let qpos = strfind(substr(s, p, slen(s) - p), needle)
        if qpos < 0
            break
        end
        let found = p + qpos + slen(needle)
        let p = found
    end
    if found < 0
        return ""
    end
    while found < slen(s)
        let c = schr(s, found)
        if (c == 32) + (c == 9) + (c == 10) + (c == 13) > 0
            let found = found + 1
        else
            break
        end
    end
    let e = found
    let depth = 0
    let in_string = 0
    let escaped = 0
    while e < slen(s)
        let c = schr(s, e)
        if in_string == 1
            # запятые/скобки внутри JSON-строки не являются разделителями
            if escaped == 1
                let escaped = 0
            else
                if c == 92
                    let escaped = 1
                else
                    if c == 34
                        let in_string = 0
                    end
                end
            end
        else
            if c == 34
                let in_string = 1
            else
                if (c == 123) + (c == 91) > 0
                    let depth = depth + 1
                else
                    if (c == 125) + (c == 93) > 0
                        if depth == 0
                            break
                        end
                        let depth = depth - 1
                    else
                        if c == 44
                            if depth == 0
                                break
                            end
                        end
                    end
                end
            end
        end
        let e = e + 1
    end
    return substr(s, found, e - found)
end

func jstr_key(s, key)
    return jstr(jraw(s, key))
end

func jnum_key(s, key, dflt)
    let v = jraw(s, key)
    if slen(v) == 0
        return dflt
    end
    # tonum("0")/("0.0") -> 0; ключ задан явно — возвращаем значение (в т.ч. 0 для greedy temp)
    return tonum(v)
end

func send_json(fd, body)
    let cr = chr(13)
    let lf = chr(10)
    let r = strcat("HTTP/1.1 200 OK", cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Content-Type: application/json; charset=utf-8")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Access-Control-Allow-Origin: *")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Content-Length: ")
    let r = strcat(r, itos(blen(body)))
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Connection: close")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, body)
    tcp_send(fd, r)
end

func send_html(fd, body)
    let cr = chr(13)
    let lf = chr(10)
    let r = strcat("HTTP/1.1 200 OK", cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Content-Type: text/html; charset=utf-8")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Access-Control-Allow-Origin: *")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Content-Length: ")
    let r = strcat(r, itos(blen(body)))
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Connection: close")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, body)
    tcp_send(fd, r)
end

func send_error(fd, code, msg)
    let body = strcat(q("error"), ": ")
    let body = strcat(body, q(json_escape(msg)))
    let body = strcat("{", strcat(body, "}"))
    let cr = chr(13)
    let lf = chr(10)
    let r = strcat("HTTP/1.1 ", code)
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Content-Type: application/json; charset=utf-8")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Access-Control-Allow-Origin: *")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Content-Length: ")
    let r = strcat(r, itos(blen(body)))
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, "Connection: close")
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, cr)
    let r = strcat(r, lf)
    let r = strcat(r, body)
    tcp_send(fd, r)
end

# --- конфигурация ---
let _explicit_model = env("NEIROMANTIK_MODEL_DIR")
let model_dir = _explicit_model
if slen(model_dir) == 0
    let model_dir = "kokan/weights/neiromantik-v0.11/best"
end
let ni = env("NEIRO_NI")
if slen(ni) == 0
    let ni = "./ni"
end
let model_name = env("NEIRO_OLLAMA_MODEL")
if slen(model_name) == 0
    let model_name = "neiromantik"
end
let ready = 0
if slen(_explicit_model) > 0
    let ready = 1
end
if streq(env("NEIRO_SERVE_AUTO"), "1") == 1
    let ready = 1
end
let port = 11434
if slen(env("NEIRO_OLLAMA_PORT")) > 0
    let port = tonum(env("NEIRO_OLLAMA_PORT"))
end
if argc() >= 1
    let port = tonum(arg(0))
end
let steps = tonum(env("NEIROMANTIK_STEPS"))
if steps <= 0
    let steps = 80
end
let temp = tonum(env("NEIROMANTIK_TEMP"))
if temp < 0
    # Диалоговая модель выучила реплика->ответ в greedy-режиме; сэмплинг 0.8
    # размывает даже точные совпадения. env может явно задать температуру.
    let temp = 0
end
let topk = tonum(env("NEIROMANTIK_TOP_K"))
if topk <= 0
    let topk = 16
end
let topp = tonum(env("NEIROMANTIK_TOP_P"))
if topp <= 0
    let topp = 0.9
end
let seed = tonum(env("NEIROMANTIK_SEED"))
if seed <= 0
    let seed = 42
end

if ready == 1
    if exec(strcat("test -f ", strcat(shq(model_dir), "/vocab.txt"))) != 0
        print "neiro_serve: нет vocab.txt в ", model_dir
        print "укажи NEIROMANTIK_MODEL_DIR с чекпоинтом neiromantik"
        exit(1)
    end
end

let srv = tcp_listen(port)
if srv < 0
    print "neiro_serve: не удалось слушать порт ", port
    exit(1)
end
if ready == 1
    print "neiro_serve: модель=", model_name, " dir=", model_dir, " port=", port
else
    print "neiro_serve: выбор модели в веб-интерфейсе http://127.0.0.1:", port, "/  (port=", port, ")"
    print "neiro_serve: после выбора модель будет запущена автоматически"
end

let crlf = strcat(chr(13), chr(10))
let crlf2 = strcat(crlf, crlf)
let tmp = "/tmp/neiro_ollama_resp.txt"
let ui_path = "tools/neiro_chat.html"
let select_path = "tools/neiro_select.html"

while 1
    let c = tcp_accept(srv)
    if c < 0
        break
    end
    let req = ""
    let guard = 0
    while strfind(req, crlf2) < 0
        let chunk = tcp_recv(c, 1)
        if slen(chunk) == 0
            break
        end
        let req = strcat(req, chunk)
        let guard = guard + 1
        if guard > 262144
            break
        end
    end

    let first = req
    let le = strfind(req, crlf)
    if le >= 0
        let first = substr(req, 0, le)
    end
    let body = ""
    let cl = 0
    let cp = strfind(req, "Content-Length:")
    if cp >= 0
        let v = substr(req, cp + 15, slen(req) - cp - 15)
        let cl = tonum(v)
    end
    if cl > 0
        # Content-Length считает БАЙТЫ, поэтому сравниваем blen, а не slen:
        # с кириллицей slen(body) < cl, и tcp_recv ждал несуществующие байты.
        while blen(body) < cl
            let chunk = tcp_recv(c, cl - blen(body))
            if blen(chunk) == 0
                break
            end
            let body = strcat(body, chunk)
        end
    end

    if (strfind(first, "GET / ") >= 0) + (strfind(first, "GET /index.html") >= 0) > 0
        if ready == 1
            let page = read_text(ui_path)
            if slen(page) == 0
                send_error(c, "500", "ui not found: tools/neiro_chat.html")
            else
                send_html(c, page)
            end
        else
            let page = read_text(select_path)
            if slen(page) == 0
                send_error(c, "500", "ui not found: tools/neiro_select.html")
            else
                send_html(c, page)
            end
        end
    else
        if strfind(first, "OPTIONS ") >= 0
            let cr = chr(13)
            let lf = chr(10)
            let r = strcat("HTTP/1.1 204 No Content", cr)
            let r = strcat(r, lf)
            let r = strcat(r, "Access-Control-Allow-Origin: *")
            let r = strcat(r, cr)
            let r = strcat(r, lf)
            let r = strcat(r, "Access-Control-Allow-Methods: GET, POST, OPTIONS")
            let r = strcat(r, cr)
            let r = strcat(r, lf)
            let r = strcat(r, "Access-Control-Allow-Headers: Content-Type")
            let r = strcat(r, cr)
            let r = strcat(r, lf)
            let r = strcat(r, "Content-Length: 0")
            let r = strcat(r, cr)
            let r = strcat(r, lf)
            let r = strcat(r, "Connection: close")
            let r = strcat(r, cr)
            let r = strcat(r, lf)
            let r = strcat(r, cr)
            let r = strcat(r, lf)
            tcp_send(c, r)
        else
            if strfind(first, "GET /api/current") >= 0
                let r = "{"
                let r = strcat(r, q("model"))
                let r = strcat(r, ": ")
                let r = strcat(r, q(json_escape(model_name)))
                let r = strcat(r, ", ")
                let r = strcat(r, q("path"))
                let r = strcat(r, ": ")
                let r = strcat(r, q(json_escape(model_dir)))
                let r = strcat(r, ", ")
                let r = strcat(r, q("ready"))
                let r = strcat(r, ": ")
                if ready == 1
                    let r = strcat(r, "true")
                else
                    let r = strcat(r, "false")
                end
                let r = strcat(r, "}")
                send_json(c, r)
            else
                if strfind(first, "GET /api/models") >= 0
                exec("python3 tools/list_neiro_models.py > /tmp/neiro_models.json 2>/dev/null")
                let mjson = read_text("/tmp/neiro_models.json")
                if slen(mjson) == 0
                    let fb = strcat("{", strcat(q("models"), ":[],"))
                    let fb = strcat(fb, strcat(q("suggested"), ":"))
                    let fb = strcat(fb, strcat(q(""), ","))
                    let fb = strcat(fb, strcat(q("error"), ":"))
                    let fb = strcat(fb, strcat(q("list failed"), "}"))
                    send_json(c, fb)
                else
                    send_json(c, mjson)
                end
            else
                if strfind(first, "POST /api/select") >= 0
                    let spath = jstr_key(body, "path")
                    if slen(spath) == 0
                        send_error(c, "400", "path required")
                    else
                        if exec(strcat("test -f ", strcat(shq(spath), "/vocab.txt"))) != 0
                            send_error(c, "400", "vocab.txt not found in selected path")
                        else
                            let model_dir = spath
                            let model_name = env("NEIRO_OLLAMA_MODEL")
                            if slen(model_name) == 0
                                let model_name = "neiromantik"
                            end
                            let ready = 1
                            let r = strcat("{", strcat(q("ok"), ": true, "))
                            let r = strcat(r, strcat(q("path"), ": "))
                            let r = strcat(r, strcat(q(json_escape(model_dir)), ", "))
                            let r = strcat(r, strcat(q("model"), ": "))
                            let r = strcat(r, strcat(q(json_escape(model_name)), "}"))
                            send_json(c, r)
                            print "neiro_serve: модель выбрана ->", model_dir
                        end
                    end
                else
                    let is_sess = 0
                    if strfind(first, "/api/sessions") >= 0
                        let is_sess = 1
                    end
                    if is_sess == 1
                        let sp1 = strfind(first, " ")
                        let rpath = substr(first, sp1 + 1, slen(first) - sp1 - 1)
                        let sp2 = strfind(rpath, " ")
                        if sp2 >= 0
                            let rpath = substr(rpath, 0, sp2)
                        end
                        let sess_tmp = "/tmp/neiro_sess.json"
                        let sess_data_tmp = "/tmp/neiro_sess_data.json"
                        if (streq(rpath, "/api/sessions") == 1) + (streq(rpath, "/api/sessions/") == 1) > 0
                            if strfind(first, "GET ") == 0
                                exec("python3 tools/neiro_chat_sessions.py list > /tmp/neiro_sess.json 2>/dev/null")
                                let sj = read_text(sess_tmp)
                                if slen(sj) == 0
                                    send_json(c, strcat("{", strcat(q("sessions"), ":[]}")))
                                else
                                    send_json(c, sj)
                                end
                            else
                                if strfind(first, "POST ") == 0
                                    let stitle = jstr_key(body, "title")
                                    let smodel = jstr_key(body, "model")
                                    let smdir = jstr_key(body, "model_dir")
                                    if slen(smodel) == 0
                                        let smodel = model_name
                                    end
                                    if slen(smdir) == 0
                                        let smdir = model_dir
                                    end
                                    let scmd = "python3 tools/neiro_chat_sessions.py create "
                                    let scmd = strcat(scmd, strcat(shq(stitle), " "))
                                    let scmd = strcat(scmd, strcat(shq(smodel), " "))
                                    let scmd = strcat(scmd, strcat(shq(smdir), " > /tmp/neiro_sess.json 2>/dev/null"))
                                    exec(scmd)
                                    let sj = read_text(sess_tmp)
                                    if slen(sj) == 0
                                        send_error(c, "500", "session create failed")
                                    else
                                        send_json(c, sj)
                                    end
                                else
                                    send_error(c, "405", "method not allowed")
                                end
                            end
                        else
                            let sid = substr(rpath, 14, slen(rpath) - 14)
                            let is_export = 0
                            let epos = strfind(sid, "/export")
                            if epos >= 0
                                let sid = substr(sid, 0, epos)
                                let is_export = 1
                            end
                            if slen(sid) > 0
                                let slast = schr(sid, slen(sid) - 1)
                                if slast == 47
                                    let sid = substr(sid, 0, slen(sid) - 1)
                                end
                            end
                            if slen(sid) == 0
                                send_error(c, "400", "missing session id")
                            else
                                if strfind(first, "DELETE ") == 0
                                    let scmd = strcat("python3 tools/neiro_chat_sessions.py delete ", shq(sid))
                                    let scmd = strcat(scmd, " > /tmp/neiro_sess.json 2>/dev/null")
                                    exec(scmd)
                                    let sj = read_text(sess_tmp)
                                    if slen(sj) == 0
                                        send_json(c, strcat("{", strcat(q("ok"), ":true}")))
                                    else
                                        send_json(c, sj)
                                    end
                                else
                                    if strfind(first, "GET ") == 0
                                        let scmd = strcat("python3 tools/neiro_chat_sessions.py get ", shq(sid))
                                        let scmd = strcat(scmd, " > /tmp/neiro_sess.json 2>/dev/null")
                                        exec(scmd)
                                        let sj = read_text(sess_tmp)
                                        if slen(sj) == 0
                                            send_error(c, "404", "session not found")
                                        else
                                            if is_export == 1
                                                let cr2 = chr(13)
                                                let lf2 = chr(10)
                                                let hdr = strcat("HTTP/1.1 200 OK", cr2)
                                                let hdr = strcat(hdr, lf2)
                                                let hdr = strcat(hdr, "Content-Type: application/json; charset=utf-8")
                                                let hdr = strcat(hdr, cr2)
                                                let hdr = strcat(hdr, lf2)
                                                let hdr = strcat(hdr, "Content-Disposition: attachment; filename=")
                                                let hdr = strcat(hdr, strcat(chr(34), strcat(sid, strcat(".json", chr(34)))))
                                                let hdr = strcat(hdr, cr2)
                                                let hdr = strcat(hdr, lf2)
                                                let hdr = strcat(hdr, "Access-Control-Allow-Origin: *")
                                                let hdr = strcat(hdr, cr2)
                                                let hdr = strcat(hdr, lf2)
                                                let hdr = strcat(hdr, strcat("Content-Length: ", itos(blen(sj))))
                                                let hdr = strcat(hdr, cr2)
                                                let hdr = strcat(hdr, lf2)
                                                let hdr = strcat(hdr, "Connection: close")
                                                let hdr = strcat(hdr, cr2)
                                                let hdr = strcat(hdr, lf2)
                                                let hdr = strcat(hdr, cr2)
                                                let hdr = strcat(hdr, lf2)
                                                tcp_send(c, hdr)
                                                tcp_send(c, sj)
                                            else
                                                send_json(c, sj)
                                            end
                                        end
                                    else
                                        if (strfind(first, "PUT ") == 0) + (strfind(first, "POST ") == 0) > 0
                                            write_text(sess_data_tmp, body)
                                            let scmd = strcat("python3 tools/neiro_chat_sessions.py save ", shq(sid))
                                            let scmd = strcat(scmd, strcat(" ", strcat(shq(sess_data_tmp), " > /tmp/neiro_sess.json 2>/dev/null")))
                                            exec(scmd)
                                            let sj = read_text(sess_tmp)
                                            if slen(sj) == 0
                                                send_error(c, "500", "session save failed")
                                            else
                                                send_json(c, sj)
                                            end
                                        else
                                            send_error(c, "405", "method not allowed")
                                        end
                                    end
                                end
                            end
                        end
                    else
                        if strfind(first, "GET /api/tags") >= 0
                        if ready == 0
                            send_error(c, "503", "model not selected")
                        else
                let r = "{"
                let r = strcat(r, q("models"))
                let r = strcat(r, ": [{")
                let r = strcat(r, q("name"))
                let r = strcat(r, ": ")
                let r = strcat(r, q(json_escape(model_name)))
                let r = strcat(r, ", ")
                let r = strcat(r, q("model"))
                let r = strcat(r, ": ")
                let r = strcat(r, q(json_escape(model_name)))
                let r = strcat(r, ", ")
                let r = strcat(r, q("modified_at"))
                let r = strcat(r, ": ")
                let r = strcat(r, q("2026-11-17T00:00:00Z"))
                let r = strcat(r, ", ")
                let r = strcat(r, q("size"))
                let r = strcat(r, ": 0, ")
                let r = strcat(r, q("digest"))
                let r = strcat(r, ": ")
                let r = strcat(r, q(json_escape(model_name)))
                let r = strcat(r, ", ")
                let r = strcat(r, q("details"))
                let r = strcat(r, ": {")
                let r = strcat(r, q("family"))
                let r = strcat(r, ": ")
                let r = strcat(r, q("neiromantik"))
                let r = strcat(r, ", ")
                let r = strcat(r, q("parameter_size"))
                let r = strcat(r, ": ")
                let r = strcat(r, q("char-LM"))
                let r = strcat(r, ", ")
                let r = strcat(r, q("quantization_level"))
                let r = strcat(r, ": ")
                let r = strcat(r, q("f64"))
                let r = strcat(r, "}]}")
                send_json(c, r)
                        end
            else
                if strfind(first, "GET /api/version") >= 0
                    # 0.7.0.7: версия рантайма динамически (version()), без хардкода
                    let vbody = strcat(q("version"), strcat(": ", strcat(version(), "-neiromantik")))
                    let vbody = strcat("{", strcat(vbody, "}"))
                    send_json(c, vbody)
                else
                    # --- инструменты: web-морда ---
                    let is_tools = 0
                    if (strfind(first, "GET /tools ") >= 0) + (strfind(first, "GET /tools/") >= 0) > 0
                        let is_tools = 1
                    end
                    if (strfind(first, "GET /api/tools") >= 0) + (strfind(first, "POST /api/tools/run") >= 0) > 0
                        let is_tools = 2
                    end
                    if is_tools == 1
                        let tpath = "tools/neiro_tools_index.html"
                        if (strfind(first, "GET /tools ") >= 0) + (strfind(first, "GET /tools/ ") >= 0) > 0
                            let tpath = "tools/neiro_tools_index.html"
                        else
                            # /tools/<id> -> tools/neiro_tool_<id>.html (только [a-z0-9_-])
                            let p1 = strfind(first, "GET /tools/")
                            if p1 >= 0
                                let rest = substr(first, p1 + 11, slen(first) - p1 - 11)
                                let sp = strfind(rest, " ")
                                if sp >= 0
                                    let tid = substr(rest, 0, sp)
                                else
                                    let tid = rest
                                end
                                if slen(tid) > 0
                                    # только [a-z0-9_-]: иначе путь мог бы выйти за tools/
                                    let tid_ok = 1
                                    let ti = 0
                                    while ti < slen(tid)
                                        let ch = bchr(tid, ti)
                                        if (ch < 48) + (ch > 57) > 0
                                            if (ch < 97) + (ch > 122) > 0
                                                if (ch != 95) + (ch != 45) > 0
                                                    let tid_ok = 0
                                                end
                                            end
                                        end
                                        let ti = ti + 1
                                    end
                                    if tid_ok == 1
                                        let tpath = strcat("tools/neiro_tool_", strcat(tid, ".html"))
                                    else
                                        let tpath = "tools/neiro_tool__.html"
                                    end
                                end
                            end
                        end
                        let page = read_text(tpath)
                        if slen(page) == 0
                            send_error(c, "404", "tool page not found")
                        else
                            send_html(c, page)
                        end
                    else
                        if is_tools == 2
                            if strfind(first, "GET /api/tools") >= 0
                                let r = strcat("{", strcat(q("ok"), ": true, "))
                                let r = strcat(r, strcat(q("hint"), ": "))
                                let r = strcat(r, strcat(q("use /tools pages or POST /api/tools/run"), "}"))
                                send_json(c, r)
                            else
                                # POST /api/tools/run {"tool":"id","arg":"..."}
                                let tool = jstr_key(body, "tool")
                                let arg1 = jstr_key(body, "arg")
                                let arg2 = jstr_key(body, "arg2")
                                let outp = "/tmp/neiro_tool_out.txt"
                                let cmd = ""
                                let okrun = 1
                                if streq(tool, "ui") == 1
                                    let lang = "ru"
                                    if slen(arg1) > 0
                                        let lang = arg1
                                    end
                                    let tgt = ""
                                    if slen(arg2) > 0
                                        let tgt = strcat(" ", shq(arg2))
                                    end
                                    let cmd = strcat(ni, " ui ")
                                    let cmd = strcat(cmd, strcat(shq(lang), strcat(" once", tgt)))
                                end
                                if streq(tool, "hw") == 1
                                    let cmd = "sh tools/hw.sh"
                                end
                                if streq(tool, "profile") == 1
                                    let cmd = "sh tools/profile.sh"
                                end
                                if streq(tool, "probe") == 1
                                    let p = "11434"
                                    if slen(arg1) > 0
                                        let p = arg1
                                    end
                                    let cmd = strcat(ni, " tools/neiro_probe.nr ")
                                    let cmd = strcat(cmd, shq(p))
                                end
                                if streq(tool, "generate") == 1
                                    let prompt = arg1
                                    if slen(prompt) == 0
                                        let prompt = "Привет"
                                    end
                                    let gsteps = "60"
                                    if slen(arg2) > 0
                                        let gsteps = arg2
                                    end
                                    let cmd = strcat("sh ", shq("tools/generate_auto.sh"))
                                    let cmd = strcat(cmd, strcat(shq(model_dir), " "))
                                    let cmd = strcat(cmd, strcat(shq(prompt), " "))
                                    let cmd = strcat(cmd, gsteps)
                                end
                                if streq(tool, "corpus_stats") == 1
                                    let path = "kokan/data.books.txt"
                                    if slen(arg1) > 0
                                        let path = arg1
                                    end
                                    let cmd = strcat(ni, " models/neiromantik/corpus_stats.nr ")
                                    let cmd = strcat(cmd, shq(path))
                                end
                                if streq(tool, "gpu") == 1
                                    let cmd = "sh tools/gpu.sh"
                                end
                                if slen(cmd) == 0
                                    let msg = "tool is not runnable from web UI (use console command shown on page)"
                                    let r = strcat("{", strcat(q("ok"), ": false, "))
                                    let r = strcat(r, strcat(q("error"), ": "))
                                    let r = strcat(r, strcat(q(json_escape(msg)), ", "))
                                    let r = strcat(r, strcat(q("output"), ": "))
                                    let r = strcat(r, strcat(q(""), "}"))
                                    send_json(c, r)
                                else
                                    # без жёсткого пути: сервер и страницы /tools работают из CWD
                                    let fullcmd = strcat("timeout 120 ", cmd)
                                    let fullcmd = strcat(fullcmd, " > ")
                                    let fullcmd = strcat(fullcmd, shq(outp))
                                    let fullcmd = strcat(fullcmd, " 2>&1; echo [exit=$?] >> ")
                                    let fullcmd = strcat(fullcmd, shq(outp))
                                    exec(fullcmd)
                                    let outtxt = read_text(outp)
                                    let r = strcat("{", strcat(q("ok"), ": true, "))
                                    let r = strcat(r, strcat(q("tool"), ": "))
                                    let r = strcat(r, strcat(q(json_escape(tool)), ", "))
                                    let r = strcat(r, strcat(q("cmd"), ": "))
                                    let r = strcat(r, strcat(q(json_escape(cmd)), ", "))
                                    let r = strcat(r, strcat(q("output"), ": "))
                                    let r = strcat(r, strcat(q(json_escape(outtxt)), "}"))
                                    send_json(c, r)
                                end
                            end
                        else
                            if (strfind(first, "POST /api/generate") >= 0) + (strfind(first, "POST /api/chat") >= 0) > 0
                                if ready == 0
                                    send_error(c, "503", "model not selected; open / to choose model")
                                else
                                let prompt = jstr_key(body, "prompt")
                                if slen(prompt) == 0
                                    if strfind(first, "/api/chat") >= 0
                                        let prompt = jstr_key(body, "content")
                                    end
                                end
                                let nsteps = jnum_key(body, "num_predict", steps)
                                let ptemp = jnum_key(body, "temperature", temp)
                                if slen(prompt) == 0
                                    send_error(c, "400", "empty prompt")
                                else
                                    let cmd = strcat("sh ", shq("tools/generate_auto.sh"))
                                    let cmd = strcat(cmd, " ")
                                    let cmd = strcat(cmd, strcat(shq(model_dir), " "))
                                    let cmd = strcat(cmd, strcat(shq(prompt), " "))
                                    let cmd = strcat(cmd, strcat(itos(nsteps), " "))
                                    let cmd = strcat(cmd, strcat(tostr(ptemp), " "))
                                    let cmd = strcat(cmd, strcat(itos(topk), " "))
                                    let cmd = strcat(cmd, strcat(tostr(topp), " "))
                                    let cmd = strcat(cmd, strcat(itos(seed), " "))
                                    let cmd = strcat(cmd, "0 8 1 1 > ")
                                    let cmd = strcat(cmd, shq(tmp))
                                    exec(cmd)
                                    let full = read_text(tmp)
                                    let ans = full
                                    if strfind(full, prompt) == 0
                                        let ans = substr(full, slen(prompt), slen(full) - slen(prompt))
                                    end
                                    # генераторы с stop_nl оставляют разделитель '\n' после промпта
                                    while slen(ans) > 0
                                        if schr(ans, 0) != 10
                                            break
                                        end
                                        let ans = substr(ans, 1, slen(ans) - 1)
                                    end
                                    if strfind(first, "/api/chat") >= 0
                                        let r = strcat("{", strcat(q("model"), ": "))
                                        let r = strcat(r, strcat(q(json_escape(model_name)), ", "))
                                        let r = strcat(r, q("message"))
                                        let r = strcat(r, ": {")
                                        let r = strcat(r, strcat(q("role"), ": "))
                                        let r = strcat(r, strcat(q("assistant"), ", "))
                                        let r = strcat(r, strcat(q("content"), ": "))
                                        let r = strcat(r, strcat(q(json_escape(ans)), "}, "))
                                        let r = strcat(r, strcat(q("done"), ": true}"))
                                        send_json(c, r)
                                    else
                                        let r = strcat("{", strcat(q("model"), ": "))
                                        let r = strcat(r, strcat(q(json_escape(model_name)), ", "))
                                        let r = strcat(r, strcat(q("created_at"), ": "))
                                        let r = strcat(r, strcat(q("2026-11-17T00:00:00Z"), ", "))
                                        let r = strcat(r, strcat(q("response"), ": "))
                                        let r = strcat(r, strcat(q(json_escape(ans)), ", "))
                                        let r = strcat(r, q("done"))
                                        let r = strcat(r, ": true, ")
                                        let r = strcat(r, strcat(q("done_reason"), ": "))
                                        let r = strcat(r, strcat(q("stop"), ", "))
                                        let r = strcat(r, strcat(q("eval_count"), ": "))
                                        let r = strcat(r, strcat(itos(nsteps), ", "))
                                        let r = strcat(r, strcat(q("context"), ": []}"))
                                        send_json(c, r)
                                    end
                                end
                                end
                            else
                                send_error(c, "404", "unknown path")
                            end
                        end
                    end
                end
            end
        end
            end
            end
        end
    end
    end
    tcp_close(c)
end
tcp_close(srv)
