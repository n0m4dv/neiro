# neiro v0.2: интерфейс "emanations" (T3)
# Программа на neiro вызывает мост к локальной LLM.
# Если Ollama не запущена — печатается локальная подсказка neiro.

func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end

print "=== emanations ==="
let rc = exec("tools/emanations.sh 'обучить сеть на xor'")
print "код завершения emanations:", rc

assert(rc != 126, "emanations: script must be executable")
if rc == 0
    assert(1, "emanations: ok")
else
    assert(rc == 2, "emanations: fallback without Ollama")
end
