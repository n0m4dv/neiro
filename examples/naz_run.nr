# neiro v0.3: исполнить программу, записанную в NAZ

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

func assert_str(a, b, name)
    assert(streq(a, b), name)
end

let prog = нейро("печать 1 + 2")
печать "NAZ:     ", prog
let run_code = naz_run(prog)
печать "код:     ", run_code

# naz_exec декодирует NAZ в обычную команду и передаёт /bin/sh -c
let cmd = нейро("echo naz-exec-ok")
let exec_code = naz_exec(cmd)
печать "naz_exec:", exec_code

assert_str(разнейро(prog), "печать 1 + 2", "naz_run: roundtrip")
assert(run_code == 0, "naz_run: successful program exit code 0")
assert(exec_code == 0, "naz_exec: command exit code 0")
