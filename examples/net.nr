# neiro v0.3: нативный TCP-клиент и HTTP POST (без curl/python)

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

let fd = tcp_connect("127.0.0.1", 18080)
print "tcp_connect fd =", fd
if fd >= 0
    let sent = tcp_send(fd, "ping")
    print "tcp_send =", sent
    let closed = tcp_close(fd)
    print "tcp_close =", closed
    assert(sent > 0, "net: send bytes")
    assert(closed == 1, "net: close")

    let answer = http_post("localhost", 18080, "/api/generate", "x")
    print "http_post =", answer
    assert(slen(answer) > 0, "net: http response non-empty")
else
    assert(fd == -1, "net: connect failure is -1")
    print "http_post = (пропущено: сервер не запущен)"
end
