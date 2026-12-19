# http_srv.nr — одноразовый HTTP-сервер на чистом neiro (замена python-фикстуры
# в make test). Слушает 127.0.0.1:<port>, принимает одно соединение, читает
# запрос до конца заголовков (\r\n\r\n), отвечает 200 OK с телом <body>
# (Content-Length, Connection: close) и закрывает оба сокета.
# Usage: ni examples/http_srv.nr [port] [body]
#   port : по умолчанию 18081
#   body : по умолчанию "NEIRO_HTTP_OK"
# Только loopback, IPv4 — как и весь сетевой стек neiro.

let port = 18081
if argc() >= 1
    let port = tonum(arg(0))
end
let body = "NEIRO_HTTP_OK"
if argc() >= 2
    let body = arg(1)
end

let srv = tcp_listen(port)
if srv < 0
    print "http_srv: listen failed on port ", port
    exit(1)
end
let c = tcp_accept(srv)
if c < 0
    print "http_srv: accept failed"
    tcp_close(srv)
    exit(1)
end

# tcp_recv(fd,max) читает до max байт или EOF; max=1 — ровно один байт,
# поэтому заголовки читаем побайтово до \r\n\r\n (keep-alive не блокирует).
let crlf2 = strcat(chr(13), strcat(chr(10), strcat(chr(13), chr(10))))
let req = ""
let guard = 0
while strfind(req, crlf2) < 0
    let chunk = tcp_recv(c, 1)
    if slen(chunk) == 0
        break
    end
    let req = strcat(req, chunk)
    let guard = guard + 1
    if guard > 65536
        break
    end
end

let resp = strcat("HTTP/1.1 200 OK", chr(13))
let resp = strcat(resp, strcat(chr(10), "Content-Length: "))
let resp = strcat(resp, itos(blen(body)))
let resp = strcat(resp, strcat(chr(13), chr(10)))
let resp = strcat(resp, strcat("Connection: close", crlf2))
let resp = strcat(resp, body)
tcp_send(c, resp)
tcp_close(c)
tcp_close(srv)
exit(0)