# neiro 0.2.1: NEIRO-азбука (NAZ) — русский и английский алфавиты
# в собственной, понятной neiro форме.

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

пусть текст = "Привет, neiro! Собрать язык из самого себя."
печать "текст:   ", текст
пусть код = нейро(текст)
печать "NAZ:     ", код
печать "обратно: ", разнейро(код)

# Английский алфавит переводится тем же способом.
пусть en = "Compile neiro, extend neiro."
пусть en_code = neiro(en)
печать "EN NAZ:  ", en_code
печать "EN back: ", unneiro(en_code)

# Внутренний алфавит NAZ (63 символа, допустимы в именах neiro)
# и сами алфавиты как строки языка.
печать "NAZ:     ", азбука()
печать "RU:      ", алфавит_рус()
печать "EN:      ", алфавит_англ()

# Инструкция для самокомпиляции: когда neiro сможет собирать себя,
# такие строки можно хранить и передавать прямо в NAZ-форме.
пусть шаг1 = нейро("прочитать asm/p1..p5")
пусть шаг2 = нейро("вызвать nasm и ld")
пусть шаг3 = нейро("прогнать make test")
печать "шаг1: ", разнейро(шаг1)
печать "шаг2: ", разнейро(шаг2)
печать "шаг3: ", разнейро(шаг3)

# Русские имена и операторы — часть языка.
функция сумма(a, b)
    вернуть a + b
конец

пусть счёт = 0
пока счёт < 3
    печать "счёт = ", счёт
    пусть счёт = счёт + 1
конец
печать "сумма(2, 3) = ", сумма(2, 3)

# --- утверждения: roundtrip и границы алфавитов ---
assert_str(разнейро(код), текст, "naz: RU/EN mix roundtrip")
assert_str(unneiro(en_code), en, "naz: EN roundtrip")
assert_str(разнейро(шаг1), "прочитать asm/p1..p5", "naz: instruction roundtrip")
assert_str(разнейро(шаг2), "вызвать nasm и ld", "naz: instruction 2 roundtrip")
assert_str(разнейро(шаг3), "прогнать make test", "naz: instruction 3 roundtrip")
assert_str(нейро("neiro"), "_NAZ1_ndn4n8nhne", "naz: known code for neiro")
assert(slen(азбука()) == 63, "naz: alphabet length 63")
assert(slen(алфавит_рус()) == 66, "naz: RU alphabet chars")
assert(blen(алфавит_рус()) == 132, "naz: RU alphabet bytes")
assert(slen(алфавит_англ()) == 52, "naz: EN alphabet bytes")

пусть сложный = "n0 nX nY 123 ,. !? Ёж, Я. NEIRO n"
assert_str(разнейро(нейро(сложный)), сложный, "naz: n/digits/punct/yo/caps roundtrip")

# --- NAZ внутри NAZ: повторное кодирование и повторное декодирование ---
# Код, полученный из текста, сам является строкой: его можно закодировать
# ещё раз и раскодировать обратно ровно в тот же код.
пусть код2 = нейро(код)
assert(streq(код2, код) == 0, "naz: nested encode отличается от кода")
assert_str(разнейро(код2), код, "naz: nested roundtrip -> код")
# Двойное декодирование двойного кодирования возвращает исходный текст.
assert_str(разнейро(разнейро(код2)), текст, "naz: double decode -> текст")
# Три уровня вложенности, затем три раза разнейро.
пусть глубоко = нейро(нейро(нейро(текст)))
assert_str(разнейро(глубоко), нейро(нейро(текст)), "naz: depth 3 decode 1")
assert_str(разнейро(разнейро(глубоко)), код, "naz: depth 3 decode 2")
assert_str(разнейро(разнейро(разнейро(глубоко))), текст, "naz: depth 3 decode 3")
# Пустая строка и строка-маркер: границы.
assert_str(разнейро(нейро("")), "", "naz: empty roundtrip")
assert_str(разнейро("_NAZ1_"), "", "naz: marker-only decodes to empty")
assert(blen(нейро("")) == 6, "naz: empty encodes to marker only")

assert(сумма(2, 3) == 5, "ru: function")
assert(счёт == 3, "ru: while loop")
