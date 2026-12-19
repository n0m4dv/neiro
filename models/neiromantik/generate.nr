# neiromantik v0.002.0002: генерация из сохранённых весов (greedy / temperature / top-k / top-p)
# Архитектура: 2 блока (attn + FFN ReLU), 1 голова.
# Usage: ni models/neiromantik/generate.nr [out_dir] [prompt] [steps] [temp] [top_k] [top_p] [seed] [rep_penalty] [rep_window] [math_tool]
#   temp  : 0 => greedy (default 0). >0 => sampling with temperature.
#   top_k : 0 => no limit (default 0). >0 => sample from top-k tokens.
#   top_p : 0 => off (default 0). In (0,1) => nucleus sampling by cumulative mass.
#   seed  : if >=0, seed RNG for reproducible sampling.
#   rep_penalty : subtract from logits of chars seen in the last rep_window chars (0 = off).
#   rep_window  : how many recent output chars to penalize (default 8).
#   math_tool   : 1 => сначала попробовать нативный детерминированный калькулятор
#                 (12 разделов mathgen); если он не распознал задачу — обычный LM.
#   language tool: lang_solve из langcode.core.txt включён всегда (до загрузки весов).
#   stop_nl     : 1 => остановиться на первом '\n' после промпта (диалог: ответ
#                 заканчивается новой строкой, дальше идёт следующая реплика).

func index_of(vocab, c)
    let i = 0
    let n = slen(vocab)
    while i < n
        if schr(vocab, i) == c
            return i
        end
        let i = i + 1
    end
    return 0
end

func causal_mask(S, T)
    let i = 0
    while i < T
        let j = i + 1
        while j < T
            let S = setat(S, i, j, -1000000000)
            let j = j + 1
        end
        let i = i + 1
    end
    return S
end

func fill_row_scaled_pow(P, r, V, invt)
    let W = zeros(1, V)
    let j = 0
    while j < V
        let p = at(P, r, j)
        if p < 0.000000000001
            let p = 0.000000000001
        end
        let W = setat(W, 0, j, pow(p, invt))
        let j = j + 1
    end
    return W
end

func kth_largest(W, V, k)
    let m = 1
    let val = at(W, 0, 0)
    while m <= k
        let best = 0
        let bestv = at(W, 0, 0)
        let j = 1
        while j < V
            let v = at(W, 0, j)
            if v > bestv
                let bestv = v
                let best = j
            end
            let j = j + 1
        end
        let val = bestv
        let W = setat(W, 0, best, -1)
        let m = m + 1
    end
    return val
end

func sample_from_probs(Pr, r, V, temp, topk, topp)
    if temp <= 0
        return argmaxrow(Pr, r)
    end
    let invt = 1 / temp
    let W = fill_row_scaled_pow(Pr, r, V, invt)

    if topk > 0
        if topk < V
            let Wc = zeros(1, V)
            let j = 0
            while j < V
                let Wc = setat(Wc, 0, j, at(W, 0, j))
                let j = j + 1
            end
            let thr = kth_largest(Wc, V, topk)
            let j = 0
            while j < V
                if at(W, 0, j) < thr
                    let W = setat(W, 0, j, 0)
                end
                let j = j + 1
            end
        end
    end

    let sum = 0
    let j = 0
    while j < V
        let sum = sum + at(W, 0, j)
        let j = j + 1
    end
    if sum <= 0
        return argmaxrow(Pr, r)
    end

    # top-p (nucleus): keep highest-prob tokens until cumulative mass >= topp*sum
    if topp > 0
        if topp < 1
            let cutoff = sum * topp
            let Wc = zeros(1, V)
            let j = 0
            while j < V
                let Wc = setat(Wc, 0, j, at(W, 0, j))
                let j = j + 1
            end
            let cum = 0
            let kept = 0
            while kept < V
                let best = 0
                let bestv = at(Wc, 0, 0)
                let j = 1
                while j < V
                    let v = at(Wc, 0, j)
                    if v > bestv
                        let bestv = v
                        let best = j
                    end
                    let j = j + 1
                end
                if bestv <= 0
                    let kept = V
                else
                    let cum = cum + bestv
                    let Wc = setat(Wc, 0, best, -1)
                    let kept = kept + 1
                    if cum >= cutoff
                        # zero all remaining
                        let j = 0
                        while j < V
                            if at(Wc, 0, j) >= 0
                                let W = setat(W, 0, j, 0)
                            end
                            let j = j + 1
                        end
                        let kept = V
                    end
                end
            end
            let sum = 0
            let j = 0
            while j < V
                let sum = sum + at(W, 0, j)
                let j = j + 1
            end
            if sum <= 0
                return argmaxrow(Pr, r)
            end
        end
    end

    let u = rand() * sum
    let acc = 0
    let j = 0
    while j < V - 1
        let acc = acc + at(W, 0, j)
        if acc >= u
            return j
        end
        let j = j + 1
    end
    return V - 1
end

# --- нативный математический инструмент -------------------------------------
# 33k-параметровая char-модель не обобщает арифметику на новые числа: это
# подтверждено отдельным held-out-тестом (3.7%). Поэтому inference умеет
# delegates математику детерминированному neiro-native калькулятору. Функции
# ниже работают на строках/целых через встроенные builtin'ы ядра (gcd, pow,
# strfind, substr, tonum, itos, tostr, round) и не требуют весов/Python.
# Включение: 10-й аргумент generate.nr = 1. Неподдерживаемый запрос падает
# back на обычную нейросетевую генерацию.

func math_trim(s)
    let n = slen(s)
    while n > 0
        if schr(s, 0) != 32
            break
        end
        let s = substr(s, 1, slen(s) - 1)
        let n = slen(s)
    end
    while n > 0
        if schr(s, n - 1) != 32
            break
        end
        let s = substr(s, 0, n - 1)
        let n = slen(s)
    end
    return s
end

func math_fmt(x)
    # тот же формат, что в mathgen.nr: 4 знака, хвостовые нули сняты.
    let x = round(x * 10000) / 10000
    let s = tostr(x)
    while slen(s) > 0
        let last = substr(s, slen(s) - 1, 1)
        if streq(last, "0") == 0
            break
        end
        let s = substr(s, 0, slen(s) - 1)
    end
    if slen(s) > 0
        if streq(substr(s, slen(s) - 1, 1), ".") == 1
            let s = substr(s, 0, slen(s) - 1)
        end
    end
    if slen(s) == 0
        let s = "0"
    end
    if streq(s, "-0") == 1
        let s = "0"
    end
    return s
end

func math_int(s)
    return floor(tonum(math_trim(s)))
end

# Строка состоит только из цифр (и не пуста). Нужна, чтобы факториал не
# перехватывал обычные реплики вроде «Пока!»: tonum("Пока") = 0 давал 0! = 1.
func math_is_uint(s)
    let t = math_trim(s)
    if slen(t) == 0
        return 0
    end
    let i = 0
    while i < slen(t)
        let c = schr(t, i)
        if c < 48
            return 0
        end
        if c > 57
            return 0
        end
        let i = i + 1
    end
    return 1
end

# Целое число со знаком: требуем цифровую строку, иначе «sin(x)» давал 0.
func math_is_int(s)
    let t = math_trim(s)
    if slen(t) > 0
        if schr(t, 0) == 45
            let t = substr(t, 1, slen(t) - 1)
        end
    end
    return math_is_uint(t)
end

func math_between(s, a, b)
    let p = strfind(s, a)
    if p < 0
        return ""
    end
    let start = p + slen(a)
    let rest = substr(s, start, slen(s) - start)
    let q = strfind(rest, b)
    if q < 0
        return math_trim(rest)
    end
    return math_trim(substr(rest, 0, q))
end

func math_first_token(s)
    let s = math_trim(s)
    let p = strfind(s, " ")
    if p < 0
        return s
    end
    return math_trim(substr(s, 0, p))
end

func math_last_token(s)
    let s = math_trim(s)
    let p = strfind(s, " ")
    if p < 0
        return s
    end
    return math_trim(substr(s, p + 1, slen(s) - p - 1))
end

func math_ipow(a, b)
    let r = 1
    let i = 0
    while i < b
        let r = r * a
        let i = i + 1
    end
    return r
end

# Разбор двух целых из "a,b" и из "a b" — для gcd/lcm/детерминанта.
func math_pair_comma(s)
    let p = strfind(s, ",")
    if p < 0
        return mat(1, 2, math_int(s), 0)
    end
    let a = math_int(substr(s, 0, p))
    let b = math_int(substr(s, p + 1, slen(s) - p - 1))
    return mat(1, 2, a, b)
end

# Разбор трёх целых из "a,b,c" — для физических формул.
func math_triplet_comma(s)
    let p1 = strfind(s, ",")
    if p1 < 0
        return mat(1, 3, math_int(s), 0, 0)
    end
    let a = math_int(substr(s, 0, p1))
    let rest = substr(s, p1 + 1, slen(s) - p1 - 1)
    let p2 = strfind(rest, ",")
    if p2 < 0
        return mat(1, 3, a, math_int(rest), 0)
    end
    let b = math_int(substr(rest, 0, p2))
    let c = math_int(substr(rest, p2 + 1, slen(rest) - p2 - 1))
    return mat(1, 3, a, b, c)
end

func math_pair_space(s)
    let s = math_trim(s)
    let p = strfind(s, " ")
    if p < 0
        return mat(1, 2, math_int(s), 0)
    end
    let a = math_int(substr(s, 0, p))
    let b = math_int(substr(s, p + 1, slen(s) - p - 1))
    return mat(1, 2, a, b)
end

# Факториал с потолком, чтобы не получить Inf/NaN на большом вводе.
func math_factorial(n)
    if n < 0
        return -1
    end
    if n > 12
        return -1
    end
    let r = 1
    let i = 2
    while i <= n
        let r = r * i
        let i = i + 1
    end
    return r
end

# Фибоначчи: F(0)=0, F(1)=1.
func math_fib(n)
    if n < 0
        return -1
    end
    if n > 30
        return -1
    end
    let a = 0
    let b = 1
    let i = 0
    while i < n
        let t = a + b
        let a = b
        let b = t
        let i = i + 1
    end
    return a
end

# --- арифметический парсер (рекурсивный спуск) -------------------------------
# Грамматика: expr := term {+|- term}; term := unary {*|/ unary};
# unary := -unary | +unary | pow; pow := atom [^ unary] (правоассоциативно);
# atom := число | ( expr ). Приоритеты стандартные, унарный минус слабее ^
# (-2^2 = -4), цепочки левоассоциативны (10-2-3 = 5). Состояние курсора
# передаётся явно (функции не видят глобалы): результат — mat(1,2, val, pos),
# pos = -1 — ошибка (неподдерживаемый ввод → fallback на LM). Глубина
# ограничена 24 (защита от переполнения стека значений на злонамеренных
# скобках). Деление на ноль и 0^отрицательное — ошибка, не Inf/NaN.

func mx_skip(s, p)
    let more = 1
    while more == 1
        if p >= slen(s)
            let more = 0
        else
            if schr(s, p) == 32
                let p = p + 1
            else
                let more = 0
            end
        end
    end
    return p
end

func mx_atom(s, p, d)
    if d > 24
        return mat(1, 2, 0, -1)
    end
    let p = mx_skip(s, p)
    if p >= slen(s)
        return mat(1, 2, 0, -1)
    end
    let c = schr(s, p)
    if c == 40
        let r = mx_expr(s, p + 1, d + 1)
        if at(r, 0, 1) < 0
            return r
        end
        let p2 = mx_skip(s, at(r, 0, 1))
        if p2 >= slen(s)
            return mat(1, 2, 0, -1)
        end
        if schr(s, p2) != 41
            return mat(1, 2, 0, -1)
        end
        return mat(1, 2, at(r, 0, 0), p2 + 1)
    end
    let start = p
    let seen_dot = 0
    let more = 1
    while more == 1
        if p >= slen(s)
            let more = 0
        else
            let c = schr(s, p)
            let isdig = 0
            if c >= 48
                if c <= 57
                    let isdig = 1
                end
            end
            if isdig == 1
                let p = p + 1
            else
                if c == 46
                    if seen_dot == 0
                        let seen_dot = 1
                        let p = p + 1
                    else
                        let more = 0
                    end
                else
                    let more = 0
                end
            end
        end
    end
    if p == start
        return mat(1, 2, 0, -1)
    end
    return mat(1, 2, tonum(substr(s, start, p - start)), p)
end

func mx_pow(s, p, d)
    if d > 24
        return mat(1, 2, 0, -1)
    end
    let r = mx_atom(s, p, d)
    if at(r, 0, 1) < 0
        return r
    end
    let v = at(r, 0, 0)
    let p2 = mx_skip(s, at(r, 0, 1))
    if p2 < slen(s)
        if schr(s, p2) == 94
            let r2 = mx_unary(s, p2 + 1, d + 1)
            if at(r2, 0, 1) < 0
                return r2
            end
            let e = at(r2, 0, 0)
            let out = 0
            if e == floor(e)
                if e >= 0
                    let out = math_ipow(v, e)
                else
                    if v == 0
                        return mat(1, 2, 0, -1)
                    end
                    let out = 1 / math_ipow(v, 0 - e)
                end
            else
                let out = pow(v, e)
            end
            return mat(1, 2, out, at(r2, 0, 1))
        end
    end
    return mat(1, 2, v, p2)
end

func mx_unary(s, p, d)
    if d > 24
        return mat(1, 2, 0, -1)
    end
    let p = mx_skip(s, p)
    if p >= slen(s)
        return mat(1, 2, 0, -1)
    end
    let c = schr(s, p)
    if c == 45
        let r = mx_unary(s, p + 1, d + 1)
        if at(r, 0, 1) < 0
            return r
        end
        return mat(1, 2, 0 - at(r, 0, 0), at(r, 0, 1))
    end
    if c == 43
        return mx_unary(s, p + 1, d + 1)
    end
    return mx_pow(s, p, d)
end

func mx_term(s, p, d)
    if d > 24
        return mat(1, 2, 0, -1)
    end
    let r = mx_unary(s, p, d + 1)
    if at(r, 0, 1) < 0
        return r
    end
    let v = at(r, 0, 0)
    let p = at(r, 0, 1)
    let more = 1
    while more == 1
        let p = mx_skip(s, p)
        if p >= slen(s)
            let more = 0
        else
            let c = schr(s, p)
            if c == 42
                let r2 = mx_unary(s, p + 1, d + 1)
                if at(r2, 0, 1) < 0
                    return r2
                end
                let v = v * at(r2, 0, 0)
                let p = at(r2, 0, 1)
            else
                if c == 47
                    let r2 = mx_unary(s, p + 1, d + 1)
                    if at(r2, 0, 1) < 0
                        return r2
                    end
                    let dv = at(r2, 0, 0)
                    if dv == 0
                        return mat(1, 2, 0, -1)
                    end
                    let v = v / dv
                    let p = at(r2, 0, 1)
                else
                    let more = 0
                end
            end
        end
    end
    return mat(1, 2, v, p)
end

func mx_expr(s, p, d)
    if d > 24
        return mat(1, 2, 0, -1)
    end
    let r = mx_term(s, p, d + 1)
    if at(r, 0, 1) < 0
        return r
    end
    let v = at(r, 0, 0)
    let p = at(r, 0, 1)
    let more = 1
    while more == 1
        let p = mx_skip(s, p)
        if p >= slen(s)
            let more = 0
        else
            let c = schr(s, p)
            if c == 43
                let r2 = mx_term(s, p + 1, d + 1)
                if at(r2, 0, 1) < 0
                    return r2
                end
                let v = v + at(r2, 0, 0)
                let p = at(r2, 0, 1)
            else
                if c == 45
                    let r2 = mx_term(s, p + 1, d + 1)
                    if at(r2, 0, 1) < 0
                        return r2
                    end
                    let v = v - at(r2, 0, 0)
                    let p = at(r2, 0, 1)
                else
                    let more = 0
                end
            end
        end
    end
    return mat(1, 2, v, p)
end

# tools/generated: prog_solve — программирование: сложность, системы счисления (v0.10).
# Таблица строится из models/neiromantik/prog.core.txt; LM остаётся fallback.
func prog_log2(n)
    let k = 0
    let x = 1
    while x * 2 <= n
        let x = x * 2
        let k = k + 1
    end
    return k
end
func prog_bin(n)
    if n == 0
        return "0"
    end
    let r = ""
    while n > 0
        let r = strcat(itos(n % 2), r)
        let n = floor(n / 2)
    end
    return r
end
func prog_hex(n)
    if n == 0
        return "0"
    end
    let digits = "0123456789ABCDEF"
    let r = ""
    while n > 0
        let r = strcat(substr(digits, n % 16, 1), r)
        let n = floor(n / 16)
    end
    return r
end
func prog_solve(prompt)
    let q = math_trim(prompt)
    if streq(q, "Что такое программирование?") == 1
        return " Программирование - создание инструкций для компьютера."
    end
    if streq(q, "Что такое алгоритм?") == 1
        return " Алгоритм - конечная последовательность шагов."
    end
    if streq(q, "Что такое программа?") == 1
        return " Программа - запись алгоритма на языке."
    end
    if streq(q, "Что такое переменная?") == 1
        return " Переменная - имя для хранимого значения."
    end
    if streq(q, "Что такое тип данных?") == 1
        return " Тип данных - множество значений и операций."
    end
    if streq(q, "Что такое функция?") == 1
        return " Функция - именованный блок с результатом."
    end
    if streq(q, "Что такое рекурсия?") == 1
        return " Рекурсия - вызов функции самой себя."
    end
    if streq(q, "Что такое рекуррентное отношение?") == 1
        return " Рекуррентное отношение - выражение через предыдущие члены."
    end
    if streq(q, "Что такое цикл?") == 1
        return " Цикл - повторение действий."
    end
    if streq(q, "Что такое условие?") == 1
        return " Условие - выбор ветки по проверке."
    end
    if streq(q, "Что такое комментарий?") == 1
        return " Комментарий - пояснение для человека, не код."
    end
    if streq(q, "Что такое отладка?") == 1
        return " Отладка - поиск и исправление ошибок."
    end
    if streq(q, "Что такое синтаксис?") == 1
        return " Синтаксис - правила записи кода."
    end
    if streq(q, "Что такое семантика?") == 1
        return " Семантика - смысл конструкций."
    end
    if streq(q, "Что такое массив?") == 1
        return " Массив - последовательность элементов с индексами."
    end
    if streq(q, "Что такое список?") == 1
        return " Список - элементы со ссылками друг на друга."
    end
    if streq(q, "Что такое стек?") == 1
        return " Стек - структура Last In First Out."
    end
    if streq(q, "Что такое очередь?") == 1
        return " Очередь - структура First In First Out."
    end
    if streq(q, "Что такое дерево?") == 1
        return " Дерево - узлы со связями родитель-ребенок."
    end
    if streq(q, "Что такое бинарное дерево?") == 1
        return " Бинарное дерево - узел имеет не более двух детей."
    end
    if streq(q, "Что такое граф?") == 1
        return " Граф - вершины и ребра."
    end
    if streq(q, "Что такое хеш-таблица?") == 1
        return " Хеш-таблица - доступ по ключу через функцию."
    end
    if streq(q, "Что такое куча?") == 1
        return " Куча - дерево с приоритетом корня."
    end
    if streq(q, "Что такое связанный список?") == 1
        return " Связанный список - узлы со ссылкой на следующий."
    end
    if streq(q, "Что такое индекс массива?") == 1
        return " Индекс - номер позиции элемента."
    end
    if streq(q, "Что такое сложность алгоритма?") == 1
        return " Сложность - рост затрат от размера входа."
    end
    if streq(q, "Что такое O(1)?") == 1
        return " O(1) - постоянное время."
    end
    if streq(q, "Что такое O(log n)?") == 1
        return " O(log n) - логарифмический рост."
    end
    if streq(q, "Что такое O(n)?") == 1
        return " O(n) - линейный рост."
    end
    if streq(q, "Что такое O(n log n)?") == 1
        return " O(n log n) - линейно-логарифмический рост."
    end
    if streq(q, "Что такое O(n^2)?") == 1
        return " O(n^2) - квадратичный рост."
    end
    if streq(q, "Что такое O(n^3)?") == 1
        return " O(n^3) - кубический рост."
    end
    if streq(q, "Сложность бинарного поиска.") == 1
        return " O(log n)"
    end
    if streq(q, "Сложность линейного поиска.") == 1
        return " O(n)"
    end
    if streq(q, "Сложность быстрой сортировки в среднем.") == 1
        return " O(n log n)"
    end
    if streq(q, "Сложность пузырьковой сортировки.") == 1
        return " O(n^2)"
    end
    if streq(q, "Доступ к элементу массива по индексу.") == 1
        return " O(1)"
    end
    if streq(q, "Сложность обхода дерева.") == 1
        return " O(n)"
    end
    if streq(q, "Что такое нотация O?") == 1
        return " O - верхняя оценка роста."
    end
    if streq(q, "Что такое лучший случай?") == 1
        return " Лучший случай - минимальные затраты на входе."
    end
    if streq(q, "Что такое худший случай?") == 1
        return " Худший случай - максимальные затраты на входе."
    end
    if streq(q, "Что такое объект?") == 1
        return " Объект - экземпляр класса с состоянием."
    end
    if streq(q, "Что такое класс?") == 1
        return " Класс - описание данных и поведения."
    end
    if streq(q, "Что такое наследование?") == 1
        return " Наследование - использование свойств родителя."
    end
    if streq(q, "Что такое инкапсуляция?") == 1
        return " Инкапсуляция - скрытие внутреннего устройства."
    end
    if streq(q, "Что такое полиморфизм?") == 1
        return " Полиморфизм - один интерфейс, разные реализации."
    end
    if streq(q, "Что такое абстракция?") == 1
        return " Абстракция - выделение существенного."
    end
    if streq(q, "Что такое интерфейс?") == 1
        return " Интерфейс - набор объявленных методов."
    end
    if streq(q, "Что такое паттерн?") == 1
        return " Паттерн - проверенное решение типовой задачи."
    end
    if streq(q, "Что такое синглтон?") == 1
        return " Синглтон - один экземпляр класса."
    end
    if streq(q, "Что такое фабрика?") == 1
        return " Фабрика - создание объектов без указания класса."
    end
    if streq(q, "Что такое наблюдатель?") == 1
        return " Наблюдатель - уведомление зависимых объектов."
    end
    if streq(q, "Что такое стратегия?") == 1
        return " Стратегия - взаимозаменяемые алгоритмы."
    end
    if streq(q, "Что такое адаптер?") == 1
        return " Адаптер - согласование интерфейсов."
    end
    if streq(q, "Что такое система контроля версий?") == 1
        return " Система контроля версий - история изменений кода."
    end
    if streq(q, "Что такое коммит?") == 1
        return " Коммит - зафиксированное изменение."
    end
    if streq(q, "Что такое ветка?") == 1
        return " Ветка - отдельная линия разработки."
    end
    if streq(q, "Что такое тест?") == 1
        return " Тест - проверка ожидаемого поведения."
    end
    if streq(q, "Что такое модульный тест?") == 1
        return " Модульный тест - проверка одной единицы кода."
    end
    if streq(q, "Что такое регрессия?") == 1
        return " Регрессия - сломанное прежнее поведение."
    end
    if streq(q, "Что такое рефакторинг?") == 1
        return " Рефакторинг - улучшение кода без смены поведения."
    end
    if streq(q, "Что такое дедлок?") == 1
        return " Дедлок - взаимная блокировка потоков."
    end
    if streq(q, "Что такое поток?") == 1
        return " Поток - последовательность выполнения."
    end
    if streq(q, "Что такое SQL?") == 1
        return " SQL - язык запросов к базе данных."
    end
    if streq(q, "Что такое таблица БД?") == 1
        return " Таблица - строки и столбцы данных."
    end
    if streq(q, "Что такое первичный ключ?") == 1
        return " Первичный ключ - уникальный идентификатор строки."
    end
    if strfind(q, "ops(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        let name = math_trim(substr(math_between(q, "(", ")"), 0, strfind(math_between(q, "(", ")"), ",")))
        let n = at(v, 0, 1)
        if streq(name, "constant") == 1
            return " 1"
        end
        let k = prog_log2(n)
        if streq(name, "log") == 1
            return strcat(" ", itos(k))
        end
        if streq(name, "linear") == 1
            return strcat(" ", itos(n))
        end
        if streq(name, "nlog") == 1
            return strcat(" ", itos(n * k))
        end
        if streq(name, "quadratic") == 1
            return strcat(" ", itos(n * n))
        end
        if streq(name, "cubic") == 1
            return strcat(" ", itos(n * n * n))
        end
    end
    if strfind(q, "bin(") == 0
        return strcat(" ", prog_bin(math_int(math_between(q, "(", ")"))))
    end
    if strfind(q, "hex(") == 0
        return strcat(" ", prog_hex(math_int(math_between(q, "(", ")"))))
    end
    if strfind(q, "frombin(") == 0
        let s = math_between(q, "(", ")")
        let v = 0
        let i = 0
        while i < slen(s)
            let v = v * 2
            if schr(s, i) == 49
                let v = v + 1
            end
            let i = i + 1
        end
        return strcat(" ", itos(v))
    end
    if strfind(q, "rev(") == 0
        let s = math_between(q, "(", ")")
        let r = ""
        let i = slen(s) - 1
        while i >= 0
            let r = strcat(r, substr(s, i, 1))
            let i = i - 1
        end
        return strcat(" ", r)
    end
    return ""
end

# tools/generated: lang_solve — языки программирования с примерами и логикой (v0.11).
# Таблица строится из models/neiromantik/langcode.core.txt; LM остаётся fallback.
func lang_solve(prompt)
    let q = math_trim(prompt)
    if streq(q, "asm: что такое регистр?") == 1
        return " Регистр - ячейка памяти внутри процессора."
    end
    if streq(q, "asm: что делает mov eax, 1?") == 1
        return " Кладёт число 1 в регистр eax."
    end
    if streq(q, "asm: что делает add eax, ebx?") == 1
        return " Складывает eax и ebx, результат в eax."
    end
    if streq(q, "asm: что делает sub eax, 1?") == 1
        return " Уменьшает eax на 1."
    end
    if streq(q, "asm: что делает inc eax?") == 1
        return " Увеличивает eax на 1."
    end
    if streq(q, "asm: что делает dec eax?") == 1
        return " Уменьшает eax на 1."
    end
    if streq(q, "asm: что делает cmp eax, ebx?") == 1
        return " Сравнивает значения и ставит флаги."
    end
    if streq(q, "asm: что делает jne label?") == 1
        return " Переход, если результат сравнения не равен."
    end
    if streq(q, "asm: что делает je label?") == 1
        return " Переход, если результат сравнения равен."
    end
    if streq(q, "asm: что делает jmp label?") == 1
        return " Безусловный переход на метку."
    end
    if streq(q, "asm: что делает call func?") == 1
        return " Вызов функции с сохранением адреса возврата."
    end
    if streq(q, "asm: что делает ret?") == 1
        return " Возврат из функции по адресу в стеке."
    end
    if streq(q, "asm: что делает push rax?") == 1
        return " Кладёт rax в стек и уменьшает rsp."
    end
    if streq(q, "asm: что делает pop rax?") == 1
        return " Берёт значение из стека в rax."
    end
    if streq(q, "asm: что делает lea rax, [rbx+8]?") == 1
        return " Загружает адрес rbx+8 в rax."
    end
    if streq(q, "asm: что делает imul eax, ebx?") == 1
        return " Умножает eax на ebx, результат в eax."
    end
    if streq(q, "asm: что делает shl eax, 3?") == 1
        return " Сдвигает eax влево на 3 бита."
    end
    if streq(q, "asm: чем section .text отличается от .data?") == 1
        return " .text хранит код, .data хранит данные."
    end
    if streq(q, "asm: что делает syscall?") == 1
        return " Передаёт управление ядру системы."
    end
    if streq(q, "asm: результат mov eax,3; add eax,2?") == 1
        return " eax равен 5."
    end
    if streq(q, "C: что делает #include?") == 1
        return " Подключает заголовочный файл."
    end
    if streq(q, "C: как объявить функцию сложения?") == 1
        return " int add(int a, int b) { return a+b; }"
    end
    if streq(q, "C: что делает int main()?") == 1
        return " Точка входа в программу."
    end
    if streq(q, "C: что делает printf?") == 1
        return " Выводит текст по формату."
    end
    if streq(q, "C: что делает scanf?") == 1
        return " Считывает ввод по формату."
    end
    if streq(q, "C: что делает malloc(16)?") == 1
        return " Выделяет 16 байт в куче."
    end
    if streq(q, "C: зачем free(p)?") == 1
        return " Освобождает память, выделенную malloc."
    end
    if streq(q, "C: что делает sizeof(int)?") == 1
        return " Возвращает размер int в байтах."
    end
    if streq(q, "C: что делает массив int a[3]?") == 1
        return " Создаёт 3 элемента с индексами 0..2."
    end
    if streq(q, "C: что делает a[0]?") == 1
        return " Доступ к первому элементу массива."
    end
    if streq(q, "C: что делает указатель p?") == 1
        return " Хранит адрес объекта в памяти."
    end
    if streq(q, "C: что делает *p?") == 1
        return " Значение по адресу p."
    end
    if streq(q, "C: что делает &x?") == 1
        return " Возвращает адрес переменной x."
    end
    if streq(q, "C: что делает if (x > 0)?") == 1
        return " Выбирает ветку при x больше нуля."
    end
    if streq(q, "C: что делает else?") == 1
        return " Ветка, если условие ложно."
    end
    if streq(q, "C: что делает for (i=0; i<3; i++)?") == 1
        return " Повторяет тело три раза."
    end
    if streq(q, "C: что делает while (x)?") == 1
        return " Повторяет тело, пока x истинно."
    end
    if streq(q, "C: что делает struct?") == 1
        return " Объединяет поля в новый тип."
    end
    if streq(q, "C: что вернёт 5 % 2?") == 1
        return " 1, остаток от деления."
    end
    if streq(q, "C: результат x=3; x++?") == 1
        return " x станет 4."
    end
    if streq(q, "C: почему нужен return?") == 1
        return " Возвращает результат из функции."
    end
    if streq(q, "C++: что делает #include iostream?") == 1
        return " Подключает ввод и выход."
    end
    if streq(q, "C++: что делает std::cout?") == 1
        return " Выводит данные в поток."
    end
    if streq(q, "C++: что делает std::vector?") == 1
        return " Динамический массив из библиотеки."
    end
    if streq(q, "C++: что делает push_back?") == 1
        return " Добавляет элемент в конец vector."
    end
    if streq(q, "C++: что делает size()?") == 1
        return " Возвращает число элементов."
    end
    if streq(q, "C++: что делает class?") == 1
        return " Описывает тип с полями и методами."
    end
    if streq(q, "C++: что делает конструктор?") == 1
        return " Инициализирует объект при создании."
    end
    if streq(q, "C++: что делает деструктор?") == 1
        return " Освобождает ресурсы при удалении объекта."
    end
    if streq(q, "C++: что делает template?") == 1
        return " Параметризует код типом."
    end
    if streq(q, "C++: что делает auto?") == 1
        return " Выводит тип переменной из значения."
    end
    if streq(q, "C++: что делает range-for?") == 1
        return " Обходит все элементы контейнера."
    end
    if streq(q, "C++: что делает unique_ptr?") == 1
        return " Владеет объектом и удаляет его автоматически."
    end
    if streq(q, "C++: что делает move?") == 1
        return " Передаёт владение без копирования."
    end
    if streq(q, "C++: что делает лямбда?") == 1
        return " Анонимная функция с захватом переменных."
    end
    if streq(q, "C++: что делает sort?") == 1
        return " Упорядочивает элементы диапазона."
    end
    if streq(q, "C++: что делает virtual?") == 1
        return " Разрешает вызов метода по типу объекта."
    end
    if streq(q, "C++: что делает override?") == 1
        return " Помечает переопределение виртуального метода."
    end
    if streq(q, "C++: что делает nullptr?") == 1
        return " Нулевой указатель безопасного типа."
    end
    if streq(q, "C++: что делает const?") == 1
        return " Запрещает изменение значения."
    end
    if streq(q, "C++: результат vector a={1,2}; a.size()?") == 1
        return " 2."
    end
    if streq(q, "C#: что делает Console.WriteLine?") == 1
        return " Выводит строку и переводит строку."
    end
    if streq(q, "C#: что делает var?") == 1
        return " Компилятор сам выводит тип."
    end
    if streq(q, "C#: что делает class?") == 1
        return " Описывает ссылочный тип."
    end
    if streq(q, "C#: что делает record?") == 1
        return " Тип данных со сравнением по значениям."
    end
    if streq(q, "C#: что делает interface?") == 1
        return " Контракт методов и свойств."
    end
    if streq(q, "C#: что делает property?") == 1
        return " Поле с get и set."
    end
    if streq(q, "C#: что делает async?") == 1
        return " Помечает асинхронный метод."
    end
    if streq(q, "C#: что делает await?") == 1
        return " Ждёт результат без блокировки потока."
    end
    if streq(q, "C#: что делает Task?") == 1
        return " Представляет асинхронную операцию."
    end
    if streq(q, "C#: что делает LINQ?") == 1
        return " Запросы к коллекциям в стиле SQL."
    end
    if streq(q, "C#: что делает yield?") == 1
        return " Возвращает элементы по одному."
    end
    if streq(q, "C#: что делает using?") == 1
        return " Освобождает ресурс после блока."
    end
    if streq(q, "C#: что делает null?") == 1
        return " Отсутствие значения у ссылочного типа."
    end
    if streq(q, "C#: что делает foreach?") == 1
        return " Обход элементов коллекции."
    end
    if streq(q, "C#: что делает switch?") == 1
        return " Выбор ветки по значению выражения."
    end
    if streq(q, "C#: что делает sealed?") == 1
        return " Запрещает наследование класса."
    end
    if streq(q, "C#: что делает static?") == 1
        return " Относится к типу, а не к объекту."
    end
    if streq(q, "C#: результат массива {1,2}.Length?") == 1
        return " 2."
    end
    if streq(q, "Python: что делает def?") == 1
        return " Определяет функцию."
    end
    if streq(q, "Python: что делает import?") == 1
        return " Подключает модуль."
    end
    if streq(q, "Python: что делает len([1,2])?") == 1
        return " Возвращает 2."
    end
    if streq(q, "Python: что делает range(3)?") == 1
        return " Даёт последовательность 0,1,2."
    end
    if streq(q, "Python: что делает for x in a?") == 1
        return " Обходит элементы a по одному."
    end
    if streq(q, "Python: что делает while?") == 1
        return " Повторяет тело, пока условие истинно."
    end
    if streq(q, "Python: что делает if?") == 1
        return " Выбирает ветку по условию."
    end
    if streq(q, "Python: что делает elif?") == 1
        return " Проверяет следующее условие."
    end
    if streq(q, "Python: что делает else?") == 1
        return " Ветка, когда все условия ложны."
    end
    if streq(q, "Python: что делает try?") == 1
        return " Перехватывает исключения."
    end
    if streq(q, "Python: что делает except?") == 1
        return " Обрабатывает пойманное исключение."
    end
    if streq(q, "Python: что делает finally?") == 1
        return " Выполняется в любом случае."
    end
    if streq(q, "Python: что делает class?") == 1
        return " Определяет тип с атрибутами и методами."
    end
    if streq(q, "Python: что делает self?") == 1
        return " Ссылка на текущий объект."
    end
    if streq(q, "Python: что делает lambda?") == 1
        return " Небольшая анонимная функция."
    end
    if streq(q, "Python: что делает список [x*2 for x in a]?") == 1
        return " Создаёт список удвоенных элементов."
    end
    if streq(q, "Python: что делает dict?") == 1
        return " Хранит пары ключ-значение."
    end
    if streq(q, "Python: что делает sorted(a)?") == 1
        return " Возвращает отсортированную копию."
    end
    if streq(q, "Python: результат sum([1,2,3])?") == 1
        return " 6."
    end
    if streq(q, "Python: результат повтора ab два раза?") == 1
        return " abab."
    end
    if streq(q, "bash: что делает #!/bin/bash?") == 1
        return " Выбирает bash как интерпретатор."
    end
    if streq(q, "bash: что делает set -e?") == 1
        return " Прекращает скрипт при ошибке."
    end
    if streq(q, "bash: что делает set -u?") == 1
        return " Ошибка при пустой или не заданной переменной."
    end
    if streq(q, "bash: что делает set -o pipefail?") == 1
        return " Конвейер считается ошибкой при сбое любого этапа."
    end
    if streq(q, "bash: что делает $?") == 1
        return " Код выхода последней команды."
    end
    if streq(q, "bash: что делает $1?") == 1
        return " Первый аргумент скрипта или функции."
    end
    if streq(q, "bash: что делает $@?") == 1
        return " Все аргументы отдельными словами."
    end
    if streq(q, "bash: что делает echo?") == 1
        return " Выводит текст."
    end
    if streq(q, "bash: что делает read x?") == 1
        return " Считывает строку в переменную x."
    end
    if streq(q, "bash: что делает grep?") == 1
        return " Ищет строки по шаблону."
    end
    if streq(q, "bash: что делает sed?") == 1
        return " Преобразует текст по правилам."
    end
    if streq(q, "bash: что делает awk?") == 1
        return " Обрабатывает строки по полям."
    end
    if streq(q, "bash: что делает cat?") == 1
        return " Выводит содержимое файлов."
    end
    if streq(q, "bash: что делает pipe |?") == 1
        return " Передаёт вывод команды на вход другой."
    end
    if streq(q, "bash: что делает >?") == 1
        return " Перенаправляет вывод в файл."
    end
    if streq(q, "bash: что делает >>?") == 1
        return " Дописывает вывод в файл."
    end
    if streq(q, "bash: что делает if?") == 1
        return " Выбирает ветку по коду выхода."
    end
    if streq(q, "bash: что делает for?") == 1
        return " Перебирает слова или файлы."
    end
    if streq(q, "bash: что делает trap?") == 1
        return " Выполняет команду по сигналу или выходу."
    end
    if streq(q, "bash: что делает exit 0?") == 1
        return " Завершает скрипт с успехом."
    end
    if streq(q, "bash: результат x=3; echo $((x+2))?") == 1
        return " 5."
    end
    if streq(q, "Код: что такое условие?") == 1
        return " Проверка, выбирающая ветку выполнения."
    end
    if streq(q, "Код: что такое цикл?") == 1
        return " Повторение блока кода."
    end
    if streq(q, "Код: что такое инвариант цикла?") == 1
        return " Свойство, верное на каждой итерации."
    end
    if streq(q, "Код: что такое рекурсия?") == 1
        return " Вызов функции из самой себя."
    end
    if streq(q, "Код: чем рекурсия отличается от цикла?") == 1
        return " Рекурсия использует стек вызовов."
    end
    if streq(q, "Код: что делает логическое И?") == 1
        return " Истина только когда оба операнда истинны."
    end
    if streq(q, "Код: что делает логическое ИЛИ?") == 1
        return " Истина, если хотя бы один операнд истинен."
    end
    if streq(q, "Код: что делает НЕ?") == 1
        return " Инвертирует булево значение."
    end
    if streq(q, "Код: результат Истина и Ложь?") == 1
        return " Ложь."
    end
    if streq(q, "Код: результат Истина или Ложь?") == 1
        return " Истина."
    end
    if streq(q, "Код: результат не Ложь?") == 1
        return " Истина."
    end
    if streq(q, "Код: что такое off-by-one?") == 1
        return " Ошибка на один в границе цикла."
    end
    if streq(q, "Код: почему индексы начинаются с нуля?") == 1
        return " Индекс - смещение от начала."
    end
    if streq(q, "Код: что делает break?") == 1
        return " Прерывает ближайший цикл."
    end
    if streq(q, "Код: что делает continue?") == 1
        return " Переходит к следующей итерации."
    end
    if streq(q, "Код: что делает return?") == 1
        return " Завершает функцию и возвращает значение."
    end
    if streq(q, "Код: что делает сборщик мусора?") == 1
        return " Освобождает память, которую программа не использует."
    end
    if streq(q, "Код: что такое сложность O(n)?") == 1
        return " Время растёт линейно от размера входа."
    end
    if streq(q, "Код: что такое сложность O(log n)?") == 1
        return " Время растёт логарифмически."
    end
    if streq(q, "Код: что такое тест?") == 1
        return " Проверка ожидаемого поведения кода."
    end
    if streq(q, "Код: что такое отладка?") == 1
        return " Поиск причины неверного поведения."
    end
    return ""
end

# tools/generated: mech_solve — сопромат, гидродинамика, аэродинамика (v0.9).
# Таблица строится из models/neiromantik/mech.core.txt; LM остаётся fallback.
func mech_solve(prompt)
    let q = math_trim(prompt)
    if streq(q, "Что такое сопромат?") == 1
        return " Сопромат - наука о прочности и деформациях."
    end
    if streq(q, "Что такое напряжение?") == 1
        return " Напряжение - внутренняя сила на единицу площади."
    end
    if streq(q, "Формула нормального напряжения.") == 1
        return " sigma = F/A"
    end
    if streq(q, "Что такое деформация?") == 1
        return " Деформация - изменение формы и размеров."
    end
    if streq(q, "Что такое относительное удлинение?") == 1
        return " Относительное удлинение - прирост длины на длину."
    end
    if streq(q, "Формула относительного удлинения.") == 1
        return " eps = dL/L"
    end
    if streq(q, "Что такое модуль Юнга?") == 1
        return " Модуль Юнга - отношение напряжения к деформации."
    end
    if streq(q, "Закон Гука для растяжения.") == 1
        return " sigma = E*eps"
    end
    if streq(q, "Что такое предел прочности?") == 1
        return " Предел прочности - максимальное напряжение до разрушения."
    end
    if streq(q, "Что такое предел текучести?") == 1
        return " Предел текучести - напряжение начала пластической деформации."
    end
    if streq(q, "Что такое запас прочности?") == 1
        return " Запас прочности - отношение предела к рабочему напряжению."
    end
    if streq(q, "Что такое изгиб?") == 1
        return " Изгиб - деформация под действием момента."
    end
    if streq(q, "Что такое изгибающий момент?") == 1
        return " Изгибающий момент - момент внутренних сил при изгибе."
    end
    if streq(q, "Момент консоли с силой на конце.") == 1
        return " M = F*L"
    end
    if streq(q, "Что такое момент сопротивления?") == 1
        return " Момент сопротивления - геометрическая характеристика сечения."
    end
    if streq(q, "Момент сопротивления прямоугольника.") == 1
        return " W = b*h^2/6"
    end
    if streq(q, "Напряжение при изгибе.") == 1
        return " sigma = M/W"
    end
    if streq(q, "Что такое касательное напряжение?") == 1
        return " Касательное напряжение - сила на площади среза."
    end
    if streq(q, "Формула касательного напряжения.") == 1
        return " tau = F/A"
    end
    if streq(q, "Что такое кручение?") == 1
        return " Кручение - деформация под действием момента вращения."
    end
    if streq(q, "Напряжение при кручении.") == 1
        return " tau = T*r/J"
    end
    if streq(q, "Что такое прогиб?") == 1
        return " Прогиб - перемещение балки при изгибе."
    end
    if streq(q, "Что такое жесткость?") == 1
        return " Жесткость - способность сопротивляться деформации."
    end
    if streq(q, "Что такое статистически неопределимая система?") == 1
        return " Система - число неизвестных больше числа уравнений."
    end
    if streq(q, "Что такое гидродинамика?") == 1
        return " Гидродинамика - наука о движении жидкостей."
    end
    if streq(q, "Что такое расход жидкости?") == 1
        return " Расход - объем жидкости за единицу времени."
    end
    if streq(q, "Формула объемного расхода.") == 1
        return " Q = A*v"
    end
    if streq(q, "Уравнение неразрывности для трубы.") == 1
        return " A1*v1 = A2*v2"
    end
    if streq(q, "Что такое динамическое давление?") == 1
        return " Динамическое давление - давление движущегося потока."
    end
    if streq(q, "Формула динамического давления.") == 1
        return " q = rho*v^2/2"
    end
    if streq(q, "Что такое гидростатическое давление?") == 1
        return " Давление столба жидкости."
    end
    if streq(q, "Формула гидростатического давления.") == 1
        return " p = rho*g*h"
    end
    if streq(q, "Что такое число Рейнольдса?") == 1
        return " Рейнольдс - отношение инерции к вязкости."
    end
    if streq(q, "Формула числа Рейнольдса.") == 1
        return " Re = rho*v*L/mu"
    end
    if streq(q, "Что такое ламинарное течение?") == 1
        return " Ламинарное - слоистое течение без перемешивания."
    end
    if streq(q, "Что такое турбулентное течение?") == 1
        return " Турбулентное - хаотичное течение с вихрями."
    end
    if streq(q, "Что такое вязкость?") == 1
        return " Вязкость - сопротивление течения внутреннему трению."
    end
    if streq(q, "Что такое труба Вентури?") == 1
        return " Вентури - сужение трубы для измерения расхода."
    end
    if streq(q, "Что такое потеря давления?") == 1
        return " Потеря давления - уменьшение давления из-за сопротивления."
    end
    if streq(q, "Формула Дарси-Вейсбаха.") == 1
        return " dP = f*L/D*rho*v^2/2"
    end
    if streq(q, "Что такое напор?") == 1
        return " Напор - сумма высоты, давления и скорости."
    end
    if streq(q, "Уравнение Бернулли.") == 1
        return " p + rho*g*h + rho*v^2/2 = const"
    end
    if streq(q, "Что такое кавитация?") == 1
        return " Кавитация - образование пузырей при низком давлении."
    end
    if streq(q, "Что такое аэродинамика?") == 1
        return " Аэродинамика - наука о движении воздуха и телах в потоке."
    end
    if streq(q, "Что такое подъемная сила?") == 1
        return " Подъемная сила - сила, перпендикулярная потоку."
    end
    if streq(q, "Формула подъемной силы.") == 1
        return " L = rho*v^2*S*Cl/2"
    end
    if streq(q, "Что такое лобовое сопротивление?") == 1
        return " Сопротивление - сила, параллельная потоку."
    end
    if streq(q, "Формула лобового сопротивления.") == 1
        return " D = rho*v^2*S*Cd/2"
    end
    if streq(q, "Что такое коэффициент подъемной силы?") == 1
        return " Cl - безразмерная подъемная характеристика."
    end
    if streq(q, "Что такое коэффициент сопротивления?") == 1
        return " Cd - безразмерная характеристика сопротивления."
    end
    if streq(q, "Что такое угол атаки?") == 1
        return " Угол атаки - угол между потоком и хордой."
    end
    if streq(q, "Что такое хорда крыла?") == 1
        return " Хорда - линия от передней до задней кромки."
    end
    if streq(q, "Что такое удлинение крыла?") == 1
        return " Удлинение - квадрат размаха на площадь."
    end
    if streq(q, "Формула удлинения.") == 1
        return " AR = b^2/S"
    end
    if streq(q, "Что такое профиль крыла?") == 1
        return " Профиль - форма сечения крыла."
    end
    if streq(q, "Что такое срыв потока?") == 1
        return " Срыв - отрыв потока при большом угле атаки."
    end
    if streq(q, "Что такое индуктивное сопротивление?") == 1
        return " Индуктивное сопротивление - плата за подъемную силу."
    end
    if streq(q, "Что такое критическое число Маха?") == 1
        return " Число Маха - отношение скорости к скорости звука."
    end
    if streq(q, "Формула числа Маха.") == 1
        return " M = v/c"
    end
    if streq(q, "Что такое аэродинамическое качество?") == 1
        return " Качество - отношение подъемной силы к сопротивлению."
    end
    if strfind(q, "sigma(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0/v1))
        end
    end
    if strfind(q, "eps(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0/v1))
        end
    end
    if strfind(q, "Hooke(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0/v1))
        end
    end
    if strfind(q, "Mpl(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1))
        end
    end
    if strfind(q, "Wrect(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1*v1/6))
        end
    end
    if strfind(q, "sigmaM(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0/v1))
        end
    end
    if strfind(q, "tau(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0/v1))
        end
    end
    if strfind(q, "Qv(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1))
        end
    end
    if strfind(q, "contin(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        let v2 = gt_nth(s, 2)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1/v2))
        end
    end
    if strfind(q, "qdyn(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1*v1/2))
        end
    end
    if strfind(q, "phydro(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        let v2 = gt_nth(s, 2)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1*v2))
        end
    end
    if strfind(q, "Re(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        let v2 = gt_nth(s, 2)
        let v3 = gt_nth(s, 3)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1*v2/v3))
        end
    end
    if strfind(q, "Lift(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        let v2 = gt_nth(s, 2)
        let v3 = gt_nth(s, 3)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1*v1*v2*v3/2))
        end
    end
    if strfind(q, "Drag(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        let v2 = gt_nth(s, 2)
        let v3 = gt_nth(s, 3)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1*v1*v2*v3/2))
        end
    end
    if strfind(q, "AR(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v0/v1))
        end
    end
    if strfind(q, "Mach(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        if v1 != 0
            return strcat(" ", math_fmt(v0/v1))
        end
    end
    if strfind(q, "dP(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        let v2 = gt_nth(s, 2)
        let v3 = gt_nth(s, 3)
        let v4 = gt_nth(s, 4)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1/v2*v3*v4*v4/2))
        end
    end
    if strfind(q, "Torsion(") == 0
        let s = math_between(q, "(", ")")
        let v0 = gt_nth(s, 0)
        let v1 = gt_nth(s, 1)
        let v2 = gt_nth(s, 2)
        if v1 != 0
            return strcat(" ", math_fmt(v0*v1/v2))
        end
    end
    return ""
end

# tools/generated: gamete_solve — кибернетика и теория игр (v0.8).
# Таблица строится из models/neiromantik/gt.core.txt; LM остаётся fallback.
func gt_nth(s, i)
    let rest = s
    let k = 0
    while k < i
        let p = strfind(rest, ",")
        if p < 0
            return 0
        end
        let rest = substr(rest, p + 1, slen(rest) - p - 1)
        let k = k + 1
    end
    let p = strfind(rest, ",")
    if p < 0
        return tonum(math_trim(rest))
    end
    return tonum(math_trim(substr(rest, 0, p)))
end
func gamete_nash(s)
    let v0 = gt_nth(s, 0)
    let v1 = gt_nth(s, 1)
    let v2 = gt_nth(s, 2)
    let v3 = gt_nth(s, 3)
    let v4 = gt_nth(s, 4)
    let v5 = gt_nth(s, 5)
    let v6 = gt_nth(s, 6)
    let v7 = gt_nth(s, 7)
    let res = ""
    if v0 >= v2
        if v4 >= v5
            let res = strcat(res, " (0,0)")
        end
    end
    if v1 >= v3
        if v5 >= v4
            let res = strcat(res, " (0,1)")
        end
    end
    if v2 >= v0
        if v6 >= v7
            let res = strcat(res, " (1,0)")
        end
    end
    if v3 >= v1
        if v7 >= v6
            let res = strcat(res, " (1,1)")
        end
    end
    if slen(res) == 0
        return " нет чистых равновесий"
    end
    return res
end
func gamete_dom(s)
    let v0 = gt_nth(s, 0)
    let v1 = gt_nth(s, 1)
    let v2 = gt_nth(s, 2)
    let v3 = gt_nth(s, 3)
    if v0 >= v2
        if v1 >= v3
            return " стратегия 0 доминирует"
        end
    end
    if v2 >= v0
        if v3 >= v1
            return " стратегия 1 доминирует"
        end
    end
    return " доминирующей нет"
end
func gamete_zerosum(s)
    let v0 = gt_nth(s, 0)
    let v1 = gt_nth(s, 1)
    let v2 = gt_nth(s, 2)
    let v3 = gt_nth(s, 3)
    let v4 = gt_nth(s, 4)
    let v5 = gt_nth(s, 5)
    let v6 = gt_nth(s, 6)
    let v7 = gt_nth(s, 7)
    if v0 + v4 == v1 + v5
        if v1 + v5 == v2 + v6
            if v2 + v6 == v3 + v7
                return " игра с нулевой суммой"
            end
        end
    end
    return " игра не с нулевой суммой"
end
func gamete_solve(prompt)
    let q = math_trim(prompt)
    if streq(q, "Что такое кибернетика?") == 1
        return " Кибернетика - наука об управлении и связи."
    end
    if streq(q, "Что такое система?") == 1
        return " Система - совокупность элементов со связями."
    end
    if streq(q, "Что такое управление?") == 1
        return " Управление - воздействие для достижения цели."
    end
    if streq(q, "Что такое обратная связь?") == 1
        return " Обратная связь - передача результата на вход."
    end
    if streq(q, "Что такое отрицательная обратная связь?") == 1
        return " Отрицательная связь уменьшает отклонение от цели."
    end
    if streq(q, "Что такое положительная обратная связь?") == 1
        return " Положительная связь увеличивает отклонение."
    end
    if streq(q, "Что такое контур управления?") == 1
        return " Контур управления - замкнутый цикл воздействия."
    end
    if streq(q, "Что такое регулятор?") == 1
        return " Регулятор - устройство выработки управления."
    end
    if streq(q, "Что такое объект управления?") == 1
        return " Объект управления - то, чем управляют."
    end
    if streq(q, "Что такое задающее воздействие?") == 1
        return " Задание - желаемое значение выхода."
    end
    if streq(q, "Что такое возмущение?") == 1
        return " Возмущение - внешнее влияние на объект."
    end
    if streq(q, "Что такое ошибка управления?") == 1
        return " Ошибка - разность задания и выхода."
    end
    if streq(q, "Что такое пропорциональный регулятор?") == 1
        return " Пропорциональный регулятор выдает ошибку, умноженную на коэффициент."
    end
    if streq(q, "Что такое устойчивость системы?") == 1
        return " Устойчивость - возврат к равновесию после возмущения."
    end
    if streq(q, "Что такое переходной процесс?") == 1
        return " Переходной процесс - изменение выхода после воздействия."
    end
    if streq(q, "Что такое черный ящик?") == 1
        return " Черный ящик - система с известным входом и выходом."
    end
    if streq(q, "Что такое информация?") == 1
        return " Информация - мера устранения неопределенности."
    end
    if streq(q, "Что такое энтропия?") == 1
        return " Энтропия - мера неопределенности системы."
    end
    if streq(q, "Что такое канал связи?") == 1
        return " Канал связи - среда передачи сигнала."
    end
    if streq(q, "Что такое шум?") == 1
        return " Шум - искажение сигнала в канале."
    end
    if streq(q, "Что такое сигнал?") == 1
        return " Сигнал - носитель информации."
    end
    if streq(q, "Что такое гомеостаз?") == 1
        return " Гомеостаз - поддержание постоянства внутренней среды."
    end
    if streq(q, "Что такое самоорганизация?") == 1
        return " Самоорганизация - возникновение порядка без внешнего управления."
    end
    if streq(q, "Что такое наблюдаемость?") == 1
        return " Наблюдаемость - восстановление состояния по выходам."
    end
    if streq(q, "Что такое управляемость?") == 1
        return " Управляемость - перевод системы в нужное состояние."
    end
    if streq(q, "Что такое алгоритм управления?") == 1
        return " Алгоритм управления - правила выработки воздействия."
    end
    if streq(q, "Что такое теория игр?") == 1
        return " Теория игр - математика конфликта и сотрудничества."
    end
    if streq(q, "Что такое игра?") == 1
        return " Игра - взаимодействие по правилам с результатом."
    end
    if streq(q, "Что такое игрок?") == 1
        return " Игрок - участник, принимающий решения."
    end
    if streq(q, "Что такое стратегия?") == 1
        return " Стратегия - план действий игрока."
    end
    if streq(q, "Что такое выигрыш?") == 1
        return " Выигрыш - оценка результата для игрока."
    end
    if streq(q, "Что такое платежная матрица?") == 1
        return " Платежная матрица - таблица выигрышей по стратегиям."
    end
    if streq(q, "Что такое равновесие Нэша?") == 1
        return " Равновесие Нэша - профиль, где никто не выиграет от одностороннего изменения."
    end
    if streq(q, "Что такое доминирующая стратегия?") == 1
        return " Доминирующая стратегия - лучше других при любом ходе соперника."
    end
    if streq(q, "Что такое игра с нулевой суммой?") == 1
        return " Игра с нулевой суммой - выигрыш одного равен проигрышу другого."
    end
    if streq(q, "Что такое кооперативная игра?") == 1
        return " Кооперативная игра - игроки могут договариваться."
    end
    if streq(q, "Что такое немедленная игра?") == 1
        return " Немедленная игра - ходы одновременно без знания выбора."
    end
    if streq(q, "Что такое дерево игры?") == 1
        return " Дерево игры - последовательность ходов и ответвлений."
    end
    if streq(q, "Что такое смешанная стратегия?") == 1
        return " Смешанная стратегия - случайный выбор по вероятностям."
    end
    if streq(q, "Что такое минимакс?") == 1
        return " Минимакс - максимизация гарантированного выигрыша."
    end
    if streq(q, "Что такое дилемма заключенного?") == 1
        return " Дилемма: предательство выгодно каждому, но хуже для обоих."
    end
    if streq(q, "Что такое парето-оптимум?") == 1
        return " Парето-оптимум - нельзя улучшить одного, не ухудшив другого."
    end
    if streq(q, "Что такое выводимое соглашение?") == 1
        return " Соглашение - взаимно допустимый исход для игроков."
    end
    if streq(q, "Что такое сигнал в игре?") == 1
        return " Сигнал - действие, передающее информацию о типе игрока."
    end
    if streq(q, "Что такое репутация?") == 1
        return " Репутация - история действий, влияющая на ожидания."
    end
    if strfind(q, "control(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return strcat(" ", math_fmt(at(v, 0, 0) * at(v, 0, 1)))
    end
    if strfind(q, "error(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return strcat(" ", math_fmt(at(v, 0, 0) - at(v, 0, 1)))
    end
    if strfind(q, "feedback(") == 0
        let g = math_int(math_between(q, "(", ")"))
        if g > 0
            if g < 2
                return " устойчиво"
            end
        end
        return " неустойчиво"
    end
    if strfind(q, "nash(") == 0
        return gamete_nash(math_between(q, "(", ")"))
    end
    if strfind(q, "dom(") == 0
        return gamete_dom(math_between(q, "(", ")"))
    end
    if strfind(q, "zerosum(") == 0
        return gamete_zerosum(math_between(q, "(", ")"))
    end
    return ""
end

# tools/generated: oratio_solve — ораторское искусство: точные ответы, планы, разбор (v0.7).
# Таблица строится из models/neiromantik/oratory.core.txt; LM остаётся fallback.
func oratio_count(s, code)
    let n = 0
    let i = 0
    while i < slen(s)
        if schr(s, i) == code
            let n = n + 1
        end
        let i = i + 1
    end
    return n
end
func oratio_solve(prompt)
    let q = math_trim(prompt)
    if streq(q, "Что такое ораторское искусство?") == 1
        return " Ораторское искусство - умение убеждать словом."
    end
    if streq(q, "Что такое оратор?") == 1
        return " Оратор - человек, выступающий перед слушателями."
    end
    if streq(q, "Что такое аудитория?") == 1
        return " Аудитория - слушатели, на которых направлена речь."
    end
    if streq(q, "Что такое цель речи?") == 1
        return " Цель речи - результат, которого хочет оратор."
    end
    if streq(q, "Что такое тезис?") == 1
        return " Тезис - главная мысль речи."
    end
    if streq(q, "Что такое аргумент?") == 1
        return " Аргумент - довод в пользу тезиса."
    end
    if streq(q, "Что такое вступление?") == 1
        return " Вступление - начало речи, настраивает на тему."
    end
    if streq(q, "Что такое заключение?") == 1
        return " Заключение - конец речи с выводом."
    end
    if streq(q, "Что такое план речи?") == 1
        return " План речи: вступление, тезис, аргументы, опровержение, заключение."
    end
    if streq(q, "Что такое убеждение?") == 1
        return " Убеждение - изменение мнения слушателей через доводы."
    end
    if streq(q, "Что такое пафос?") == 1
        return " Пафос - эмоциональная окраска речи."
    end
    if streq(q, "Что такое логос?") == 1
        return " Логос - логическая сторона речи."
    end
    if streq(q, "Что такое этос?") == 1
        return " Этос - доверие к оратору."
    end
    if streq(q, "Что такое риторика?") == 1
        return " Риторика - теория и практика убеждающей речи."
    end
    if streq(q, "Что такое дикция?") == 1
        return " Дикция - ясность произношения."
    end
    if streq(q, "Что такое темп речи?") == 1
        return " Темп речи - скорость произнесения."
    end
    if streq(q, "Что такое пауза?") == 1
        return " Пауза - намеренная остановка в речи."
    end
    if streq(q, "Что такое интонация?") == 1
        return " Интонация - изменение тона для смысла."
    end
    if streq(q, "Что такое жест?") == 1
        return " Жест - движение руки для усиления смысла."
    end
    if streq(q, "Что такое контакт с аудиторией?") == 1
        return " Контакт - взгляд и реакция слушателей."
    end
    if streq(q, "Что такое метафора?") == 1
        return " Метафора - перенос значения по сходству."
    end
    if streq(q, "Что такое сравнение?") == 1
        return " Сравнение - сопоставление с союзом как."
    end
    if streq(q, "Что такое риторический вопрос?") == 1
        return " Риторический вопрос - вопрос без ответа для убеждения."
    end
    if streq(q, "Что такое повтор?") == 1
        return " Повтор - многократное произнесение для акцента."
    end
    if streq(q, "Что такое антитеза?") == 1
        return " Антитеза - противопоставление."
    end
    if streq(q, "Что такое градация?") == 1
        return " Градация - нарастание силы выражений."
    end
    if streq(q, "Что такое гипербола?") == 1
        return " Гипербола - преувеличение для выразительности."
    end
    if streq(q, "Что такое аллитерация?") == 1
        return " Аллитерация - повтор согласных звуков."
    end
    if streq(q, "Что такое ассонанс?") == 1
        return " Ассонанс - повтор гласных звуков."
    end
    if streq(q, "Что такое ирония?") == 1
        return " Ирония - насмешка под видом серьёзности."
    end
    if streq(q, "Что такое олицетворение?") == 1
        return " Олицетворение - наделение предметов признаками живого."
    end
    if streq(q, "Что такое синтаксический параллелизм?") == 1
        return " Параллелизм - одинаковое построение частей фразы."
    end
    if streq(q, "Что такое ритм речи?") == 1
        return " Ритм речи - чередование ударных и безударных."
    end
    if streq(q, "Что такое цитата?") == 1
        return " Цитата - слова другого автора в речи."
    end
    if streq(q, "Что такое академическая речь?") == 1
        return " Академическая речь - научный доклад."
    end
    if streq(q, "Что такое судебная речь?") == 1
        return " Судебная речь - защита или обвинение."
    end
    if streq(q, "Что такое политическая речь?") == 1
        return " Политическая речь - убеждение в вопросах власти."
    end
    if streq(q, "Что такое торжественная речь?") == 1
        return " Торжественная речь - по случаю праздника."
    end
    if streq(q, "Что такое импровизация?") == 1
        return " Импровизация - речь без подготовки."
    end
    if streq(q, "Что такое актуальность темы?") == 1
        return " Актуальность - значимость темы сейчас."
    end
    if streq(q, "Что такое полемика?") == 1
        return " Полемика - спор с доводами."
    end
    if streq(q, "Что такое опровержение?") == 1
        return " Опровержение - доводы против чужого тезиса."
    end
    if streq(q, "Что такое ошибка оратора?") == 1
        return " Ошибка оратора - потеря темы или перегруженность."
    end
    if streq(q, "Что такое тавтология в речи?") == 1
        return " Тавтология - повтор того же смысла."
    end
    if streq(q, "Что такое шум в речи?") == 1
        return " Шум - слова без смысла: э, м, типа."
    end
    if streq(q, "Что такое кульминация?") == 1
        return " Кульминация - высшая точка напряжения речи."
    end
    if streq(q, "Что такое призыв?") == 1
        return " Призыв - побуждение слушателей к действию."
    end
    if strfind(q, "device(") == 0
        let t = math_trim(math_between(q, "(", ")"))
        if streq(t, "метафора") == 1
            return " перенос значения по сходству"
        end
        if streq(t, "сравнение") == 1
            return " сопоставление с союзом как"
        end
        if streq(t, "риторический вопрос") == 1
            return " вопрос без ответа для убеждения"
        end
        if streq(t, "повтор") == 1
            return " многократное произнесение для акцента"
        end
        if streq(t, "антитеза") == 1
            return " противопоставление"
        end
        if streq(t, "градация") == 1
            return " нарастание силы выражений"
        end
        if streq(t, "гипербола") == 1
            return " преувеличение для выразительности"
        end
        if streq(t, "аллитерация") == 1
            return " повтор согласных звуков"
        end
        if streq(t, "ассонанс") == 1
            return " повтор гласных звуков"
        end
        if streq(t, "ирония") == 1
            return " насмешка под видом серьёзности"
        end
        if streq(t, "олицетворение") == 1
            return " наделение предметов признаками живого"
        end
        if streq(t, "параллелизм") == 1
            return " одинаковое построение частей фразы"
        end
    end
    if strfind(q, "plan(") == 0
        let t = math_trim(math_between(q, "(", ")"))
        if streq(t, "академическая") == 1
            return " актуальность, цель, методы, результаты, выводы"
        end
        if streq(t, "судебная") == 1
            return " вступление, факты, доказательства, опровержение, приговор"
        end
        if streq(t, "политическая") == 1
            return " проблема, позиция, аргументы, опровержение, призыв"
        end
        if streq(t, "торжественная") == 1
            return " повод, заслуги, ценности, благодарность, пожелание"
        end
        if streq(t, "импровизация") == 1
            return " тема, три довода, пример, вывод"
        end
    end
    if streq(q, "structure") == 1
        return " вступление, тезис, аргументы, опровержение, заключение"
    end
    if strfind(q, "разбор(") == 0
        let s = math_between(q, "(", ")")
        let ques = oratio_count(s, 63)
        let excl = oratio_count(s, 33)
        let words = oratio_count(s, 32) + 1
        let r = strcat(strcat(" вопросы=", itos(ques)), strcat(" восклицания=", itos(excl)))
        return strcat(r, strcat(" слов~", itos(words)))
    end
    return ""
end

# tools/generated: soc_solve — точные ответы по социологии и политологии (v0.6).
# Таблица строится из models/neiromantik/soc.core.txt; LM остаётся fallback.
func soc_solve(prompt)
    let q = math_trim(prompt)
    if streq(q, "Что такое социология?") == 1
        return " Социология - наука об обществе и его развитии."
    end
    if streq(q, "Что изучает социология?") == 1
        return " Социология изучает общество, группы и отношения."
    end
    if streq(q, "Что такое общество?") == 1
        return " Общество - совокупность людей и связей между ними."
    end
    if streq(q, "Что такое социальная структура?") == 1
        return " Социальная структура - устойчивая связь частей общества."
    end
    if streq(q, "Что такое социальный институт?") == 1
        return " Социальный институт - устойчивая форма организации жизни."
    end
    if streq(q, "Что такое социальная группа?") == 1
        return " Социальная группа - люди с общими признаками."
    end
    if streq(q, "Что такое статус?") == 1
        return " Статус - положение человека в структуре."
    end
    if streq(q, "Что такое социальная роль?") == 1
        return " Социальная роль - поведение, ожидаемое от статуса."
    end
    if streq(q, "Что такое социальная норма?") == 1
        return " Социальная норма - правило поведения в обществе."
    end
    if streq(q, "Что такое ценность?") == 1
        return " Ценность - значимое представление о должном."
    end
    if streq(q, "Что такое социализация?") == 1
        return " Социализация - усвоение норм и ролей обществом."
    end
    if streq(q, "Что такое стратификация?") == 1
        return " Стратификация - расположение слоев по неравенству."
    end
    if streq(q, "Что такое социальная мобильность?") == 1
        return " Мобильность - переход между слоями."
    end
    if streq(q, "Что такое девиация?") == 1
        return " Девиация - отклонение от норм."
    end
    if streq(q, "Что такое социальный конфликт?") == 1
        return " Конфликт - столкновение интересов групп."
    end
    if streq(q, "Что такое солидарность?") == 1
        return " Солидарность - единство на основе общих целей."
    end
    if streq(q, "Что такое культура?") == 1
        return " Культура - ценности, нормы и символы общества."
    end
    if streq(q, "Что такое социальный контроль?") == 1
        return " Социальный контроль - поддержание порядка обществом."
    end
    if streq(q, "Что такое класс?") == 1
        return " Класс - группа по положению в экономике."
    end
    if streq(q, "Что такое элита?") == 1
        return " Элита - группа с влиянием и ресурсами."
    end
    if streq(q, "Что такое неравенство?") == 1
        return " Неравенство - неравный доступ к ресурсам."
    end
    if streq(q, "Что такое бедность?") == 1
        return " Бедность - нехватка средств для жизни."
    end
    if streq(q, "Что такое урбанизация?") == 1
        return " Урбанизация - рост городов и городского населения."
    end
    if streq(q, "Что такое маргинализация?") == 1
        return " Маргинализация - утрата устойчивого положения в обществе."
    end
    if streq(q, "Что такое семья?") == 1
        return " Семья - институт брака и воспитания."
    end
    if streq(q, "Что такое образование?") == 1
        return " Образование - институт передачи знания."
    end
    if streq(q, "Что такое религия?") == 1
        return " Религия - институт веры и ритуала."
    end
    if streq(q, "Что такое общественное мнение?") == 1
        return " Общественное мнение - оценки большинства по вопросу."
    end
    if streq(q, "Что такое социальный капитал?") == 1
        return " Социальный капитал - ресурс связей и доверия."
    end
    if streq(q, "Что такое агентность?") == 1
        return " Агентность - способность действовать самостоятельно."
    end
    if streq(q, "Что такое демография?") == 1
        return " Демография - наука о населении."
    end
    if streq(q, "Что такое политология?") == 1
        return " Политология - наука о власти и политике."
    end
    if streq(q, "Что такое политика?") == 1
        return " Политика - отношения по поводу власти."
    end
    if streq(q, "Что такое власть?") == 1
        return " Власть - способность влиять на поведение других."
    end
    if streq(q, "Что такое государство?") == 1
        return " Государство - политическая организация общества."
    end
    if streq(q, "Что такое суверенитет?") == 1
        return " Суверенитет - независимость власти внутри и снаружи."
    end
    if streq(q, "Что такое форма правления?") == 1
        return " Форма правления - устройство высших органов власти."
    end
    if streq(q, "Что такое демократия?") == 1
        return " Демократия - власть народа через выборы."
    end
    if streq(q, "Что такое авторитаризм?") == 1
        return " Авторитаризм - власть одного или узкой группы."
    end
    if streq(q, "Что такое тоталитаризм?") == 1
        return " Тоталитаризм - контроль над всей жизнью общества."
    end
    if streq(q, "Что такое монархия?") == 1
        return " Монархия - власть одного наследственного правителя."
    end
    if streq(q, "Что такое республика?") == 1
        return " Республика - власть выборных органов."
    end
    if streq(q, "Что такое парламент?") == 1
        return " Парламент - орган законодательной власти."
    end
    if streq(q, "Что такое разделение властей?") == 1
        return " Разделение властей - законодательная, исполнительная, судебная."
    end
    if streq(q, "Что такое законодательная власть?") == 1
        return " Законодательная власть - принятие законов."
    end
    if streq(q, "Что такое исполнительная власть?") == 1
        return " Исполнительная власть - исполнение законов."
    end
    if streq(q, "Что такое судебная власть?") == 1
        return " Судебная власть - разрешение споров по закону."
    end
    if streq(q, "Что такое выборы?") == 1
        return " Выборы - избрание органов власти голосованием."
    end
    if streq(q, "Что такое политическая партия?") == 1
        return " Партия - организация для участия во власти."
    end
    if streq(q, "Что такое идеология?") == 1
        return " Идеология - система идей о порядке и цели."
    end
    if streq(q, "Что такое легитимность?") == 1
        return " Легитимность - признание власти правомерной."
    end
    if streq(q, "Что такое гражданское общество?") == 1
        return " Гражданское общество - объединения вне государства."
    end
    if streq(q, "Что такое права человека?") == 1
        return " Права человека - неотъемлемые правила достоинства."
    end
    if streq(q, "Что такое конституция?") == 1
        return " Конституция - основной закон государства."
    end
    if streq(q, "Что такое закон?") == 1
        return " Закон - обязательное правило от государства."
    end
    if streq(q, "Что такое бюрократия?") == 1
        return " Бюрократия - система управления по правилам."
    end
    if streq(q, "Что такое администрация?") == 1
        return " Администрация - орган исполнительной власти."
    end
    if streq(q, "Что такое политическая культура?") == 1
        return " Политическая культура - установки и ценности о власти."
    end
    if streq(q, "Что такое лоббирование?") == 1
        return " Лоббирование - влияние на решения ради интересов."
    end
    if streq(q, "Что такое геополитика?") == 1
        return " Геополитика - влияние географии на политику."
    end
    if streq(q, "Что такое дипломатия?") == 1
        return " Дипломатия - ведение переговоров между государствами."
    end
    if streq(q, "Что такое безопасность?") == 1
        return " Безопасность - защита от угроз."
    end
    if streq(q, "Что такое национальный интерес?") == 1
        return " Национальный интерес - цели государства."
    end
    if streq(q, "Что такое международные отношения?") == 1
        return " Международные отношения - связи между странами."
    end
    if streq(q, "Что такое публичная политика?") == 1
        return " Публичная политика - действия власти по вопросам общества."
    end
    if strfind(q, "class(") == 0
        let t = math_trim(math_between(q, "(", ")"))
        if streq(t, "демократия") == 1
            return " форма правления"
        end
        if streq(t, "монархия") == 1
            return " форма правления"
        end
        if streq(t, "республика") == 1
            return " форма правления"
        end
        if streq(t, "авторитаризм") == 1
            return " политический режим"
        end
        if streq(t, "тоталитаризм") == 1
            return " политический режим"
        end
        if streq(t, "парламент") == 1
            return " законодательная власть"
        end
        if streq(t, "суд") == 1
            return " судебная власть"
        end
        if streq(t, "семья") == 1
            return " социальный институт"
        end
        if streq(t, "образование") == 1
            return " социальный институт"
        end
        if streq(t, "религия") == 1
            return " социальный институт"
        end
        if streq(t, "государство") == 1
            return " политический институт"
        end
        if streq(t, "политика") == 1
            return " сфера общества"
        end
    end
    return ""
end

# tools/generated: logic_solve — точные логические операции и проверка правил вывода (v0.5).
# Булевы функции и именованные правила вывода; LM остаётся fallback.
func logic_and(a, b)
    if a == 1
        if b == 1
            return 1
        end
    end
    return 0
end
func logic_or(a, b)
    if a == 1
        return 1
    end
    if b == 1
        return 1
    end
    return 0
end
func logic_not(a)
    if a == 0
        return 1
    end
    return 0
end
func logic_impl(a, b)
    if a == 1
        if b == 0
            return 0
        end
    end
    return 1
end
func logic_xor(a, b)
    if a != b
        return 1
    end
    return 0
end
func logic_eqv(a, b)
    if a == b
        return 1
    end
    return 0
end
func logic_solve(prompt)
    let q = math_trim(prompt)
    if strfind(q, "and(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return strcat(" ", itos(logic_and(at(v, 0, 0), at(v, 0, 1))))
    end
    if strfind(q, "or(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return strcat(" ", itos(logic_or(at(v, 0, 0), at(v, 0, 1))))
    end
    if strfind(q, "impl(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return strcat(" ", itos(logic_impl(at(v, 0, 0), at(v, 0, 1))))
    end
    if strfind(q, "xor(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return strcat(" ", itos(logic_xor(at(v, 0, 0), at(v, 0, 1))))
    end
    if strfind(q, "eqv(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return strcat(" ", itos(logic_eqv(at(v, 0, 0), at(v, 0, 1))))
    end
    if strfind(q, "not(") == 0
        let a = math_int(math_between(q, "(", ")"))
        return strcat(" ", itos(logic_not(a)))
    end
    if streq(q, "MP") == 1
        return " верно: модус поненс"
    end
    if streq(q, "modus ponens") == 1
        return " верно: модус поненс"
    end
    if streq(q, "модус поненс") == 1
        return " верно: модус поненс"
    end
    if streq(q, "MT") == 1
        return " верно: модус толленс"
    end
    if streq(q, "modus tollens") == 1
        return " верно: модус толленс"
    end
    if streq(q, "модус толленс") == 1
        return " верно: модус толленс"
    end
    if streq(q, "HS") == 1
        return " верно: гипотетический силлогизм"
    end
    if streq(q, "гипотетический силлогизм") == 1
        return " верно: гипотетический силлогизм"
    end
    if streq(q, "DS") == 1
        return " верно: дизъюнктивный силлогизм"
    end
    if streq(q, "дизъюнктивный силлогизм") == 1
        return " верно: дизъюнктивный силлогизм"
    end
    if streq(q, "CD") == 1
        return " верно: конструктивная дилемма"
    end
    if streq(q, "конструктивная дилемма") == 1
        return " верно: конструктивная дилемма"
    end
    if streq(q, "AC") == 1
        return " ошибка: утверждение следствия"
    end
    if streq(q, "утверждение следствия") == 1
        return " ошибка: утверждение следствия"
    end
    if streq(q, "DA") == 1
        return " ошибка: отрицание основания"
    end
    if streq(q, "отрицание основания") == 1
        return " ошибка: отрицание основания"
    end
    if streq(q, "LEM") == 1
        return " верно: закон исключенного третьего"
    end
    if streq(q, "исключенное третье") == 1
        return " верно: закон исключенного третьего"
    end
    if streq(q, "LNC") == 1
        return " верно: закон непротиворечия"
    end
    if streq(q, "непротиворечие") == 1
        return " верно: закон непротиворечия"
    end
    if streq(q, "DN") == 1
        return " верно: закон двойного отрицания"
    end
    if streq(q, "двойное отрицание") == 1
        return " верно: закон двойного отрицания"
    end
    return ""
end

# tools/generated: enru_solve — точный перевод частых фраз (v0.3).
# Таблица строится из models/neiromantik/enru.core.txt; LM остаётся fallback.
func enru_solve(prompt)
    let pfx = "Переведи на английский: "
    if strfind(prompt, pfx) == 0
        let s = math_trim(substr(prompt, slen(pfx), slen(prompt) - slen(pfx)))
        if streq(s, "Привет!") == 1
            return "Hello!"
        end
        if streq(s, "Привет! Как дела?") == 1
            return "Hello! How are you?"
        end
        if streq(s, "Доброе утро!") == 1
            return "Good morning!"
        end
        if streq(s, "Добрый день!") == 1
            return "Good afternoon!"
        end
        if streq(s, "Добрый вечер!") == 1
            return "Good evening!"
        end
        if streq(s, "Спокойной ночи!") == 1
            return "Good night!"
        end
        if streq(s, "Пока!") == 1
            return "Goodbye!"
        end
        if streq(s, "До встречи!") == 1
            return "See you!"
        end
        if streq(s, "Хорошего дня!") == 1
            return "Have a nice day!"
        end
        if streq(s, "Как тебя зовут?") == 1
            return "What is your name?"
        end
        if streq(s, "Меня зовут Нейро.") == 1
            return "My name is Neiro."
        end
        if streq(s, "Кто ты?") == 1
            return "Who are you?"
        end
        if streq(s, "Я маленькая языковая модель.") == 1
            return "I am a small language model."
        end
        if streq(s, "Как ваши дела?") == 1
            return "How are you doing?"
        end
        if streq(s, "У меня всё хорошо.") == 1
            return "I am fine."
        end
        if streq(s, "Спасибо!") == 1
            return "Thank you!"
        end
        if streq(s, "Пожалуйста!") == 1
            return "You are welcome!"
        end
        if streq(s, "Извини!") == 1
            return "Sorry!"
        end
        if streq(s, "Да.") == 1
            return "Yes."
        end
        if streq(s, "Нет.") == 1
            return "No."
        end
        if streq(s, "Помоги мне.") == 1
            return "Help me."
        end
        if streq(s, "Конечно!") == 1
            return "Of course!"
        end
        if streq(s, "Я не понимаю.") == 1
            return "I do not understand."
        end
        if streq(s, "Повтори, пожалуйста.") == 1
            return "Please repeat."
        end
        if streq(s, "Говори медленнее.") == 1
            return "Speak slowly."
        end
        if streq(s, "Что это?") == 1
            return "What is this?"
        end
        if streq(s, "Где библиотека?") == 1
            return "Where is the library?"
        end
        if streq(s, "Сколько это стоит?") == 1
            return "How much does it cost?"
        end
        if streq(s, "Как погода?") == 1
            return "How is the weather?"
        end
        if streq(s, "Сегодня солнечно и тепло.") == 1
            return "Today is sunny and warm."
        end
        if streq(s, "Я люблю книги.") == 1
            return "I love books."
        end
        if streq(s, "Мне нравится учиться.") == 1
            return "I like to learn."
        end
        if streq(s, "Мы дружим.") == 1
            return "We are friends."
        end
        if streq(s, "Давай работать вместе.") == 1
            return "Let us work together."
        end
        if streq(s, "Что ты делаешь?") == 1
            return "What are you doing?"
        end
        if streq(s, "Я разговариваю с тобой.") == 1
            return "I am talking to you."
        end
        if streq(s, "Сколько тебе лет?") == 1
            return "How old are you?"
        end
        if streq(s, "Я только учусь.") == 1
            return "I am still learning."
        end
        if streq(s, "Это интересно.") == 1
            return "This is interesting."
        end
        if streq(s, "Я согласен.") == 1
            return "I agree."
        end
        if streq(s, "Не знаю.") == 1
            return "I do not know."
        end
        if streq(s, "Где я?") == 1
            return "Where am I?"
        end
        if streq(s, "Когда мы начнём?") == 1
            return "When will we start?"
        end
        if streq(s, "Почему?") == 1
            return "Why?"
        end
        if streq(s, "Потому что!") == 1
            return "Because!"
        end
        if streq(s, "один") == 1
            return "one"
        end
        if streq(s, "два") == 1
            return "two"
        end
        if streq(s, "три") == 1
            return "three"
        end
        if streq(s, "четыре") == 1
            return "four"
        end
        if streq(s, "пять") == 1
            return "five"
        end
        if streq(s, "десять") == 1
            return "ten"
        end
        if streq(s, "сто") == 1
            return "one hundred"
        end
        if streq(s, "понедельник") == 1
            return "Monday"
        end
        if streq(s, "вторник") == 1
            return "Tuesday"
        end
        if streq(s, "среда") == 1
            return "Wednesday"
        end
        if streq(s, "четверг") == 1
            return "Thursday"
        end
        if streq(s, "пятница") == 1
            return "Friday"
        end
        if streq(s, "суббота") == 1
            return "Saturday"
        end
        if streq(s, "воскресенье") == 1
            return "Sunday"
        end
        if streq(s, "красный") == 1
            return "red"
        end
        if streq(s, "синий") == 1
            return "blue"
        end
        if streq(s, "зелёный") == 1
            return "green"
        end
        if streq(s, "большой") == 1
            return "big"
        end
        if streq(s, "маленький") == 1
            return "small"
        end
        if streq(s, "хороший") == 1
            return "good"
        end
        if streq(s, "плохой") == 1
            return "bad"
        end
        if streq(s, "быстро") == 1
            return "fast"
        end
        if streq(s, "медленно") == 1
            return "slow"
        end
        if streq(s, "дом") == 1
            return "house"
        end
        if streq(s, "книга") == 1
            return "book"
        end
        if streq(s, "школа") == 1
            return "school"
        end
        if streq(s, "учитель") == 1
            return "teacher"
        end
        if streq(s, "студент") == 1
            return "student"
        end
        if streq(s, "друг") == 1
            return "friend"
        end
        if streq(s, "работа") == 1
            return "work"
        end
        if streq(s, "время") == 1
            return "time"
        end
        if streq(s, "день") == 1
            return "day"
        end
        if streq(s, "год") == 1
            return "year"
        end
        if streq(s, "вода") == 1
            return "water"
        end
        if streq(s, "огонь") == 1
            return "fire"
        end
        if streq(s, "солнце") == 1
            return "sun"
        end
        if streq(s, "луна") == 1
            return "moon"
        end
        if streq(s, "Что такое математика?") == 1
            return "What is mathematics?"
        end
        if streq(s, "Математика - наука о числах.") == 1
            return "Mathematics is the science of numbers."
        end
        if streq(s, "Что такое число?") == 1
            return "What is a number?"
        end
        if streq(s, "Число - это количество.") == 1
            return "A number is a quantity."
        end
        if streq(s, "Сложение") == 1
            return "Addition"
        end
        if streq(s, "Вычитание") == 1
            return "Subtraction"
        end
        if streq(s, "Умножение") == 1
            return "Multiplication"
        end
        if streq(s, "Деление") == 1
            return "Division"
        end
        if streq(s, "Что такое производная?") == 1
            return "What is a derivative?"
        end
        if streq(s, "Производная - скорость изменения.") == 1
            return "The derivative is the rate of change."
        end
        if streq(s, "Что такое интеграл?") == 1
            return "What is an integral?"
        end
        if streq(s, "Интеграл - площадь под кривой.") == 1
            return "The integral is the area under the curve."
        end
        if streq(s, "Что такое предел?") == 1
            return "What is a limit?"
        end
        if streq(s, "Предел - значение, к которому стремится функция.") == 1
            return "A limit is the value a function approaches."
        end
        if streq(s, "Что такое алгоритм?") == 1
            return "What is an algorithm?"
        end
        if streq(s, "Алгоритм - последовательность шагов.") == 1
            return "An algorithm is a sequence of steps."
        end
        if streq(s, "НОД - наибольший общий делитель.") == 1
            return "GCD is the greatest common divisor."
        end
        if streq(s, "Градиент - вектор частных производных.") == 1
            return "The gradient is a vector of partial derivatives."
        end
        if streq(s, "Ряд - сумма бесконечной последовательности.") == 1
            return "A series is the sum of an infinite sequence."
        end
        if streq(s, "Реши уравнение.") == 1
            return "Solve the equation."
        end
        if streq(s, "Найди производную.") == 1
            return "Find the derivative."
        end
        if streq(s, "Вычисли интеграл.") == 1
            return "Compute the integral."
        end
        if streq(s, "Докажи теорему.") == 1
            return "Prove the theorem."
        end
        if streq(s, "Ответ правильный.") == 1
            return "The answer is correct."
        end
        if streq(s, "Ответ неверный.") == 1
            return "The answer is wrong."
        end
    end
    let pfx = "Translate to Russian: "
    if strfind(prompt, pfx) == 0
        let s = math_trim(substr(prompt, slen(pfx), slen(prompt) - slen(pfx)))
        if streq(s, "Hello!") == 1
            return "Привет!"
        end
        if streq(s, "Hello! How are you?") == 1
            return "Привет! Как дела?"
        end
        if streq(s, "Good morning!") == 1
            return "Доброе утро!"
        end
        if streq(s, "Good afternoon!") == 1
            return "Добрый день!"
        end
        if streq(s, "Good evening!") == 1
            return "Добрый вечер!"
        end
        if streq(s, "Good night!") == 1
            return "Спокойной ночи!"
        end
        if streq(s, "Goodbye!") == 1
            return "Пока!"
        end
        if streq(s, "See you!") == 1
            return "До встречи!"
        end
        if streq(s, "Have a nice day!") == 1
            return "Хорошего дня!"
        end
        if streq(s, "What is your name?") == 1
            return "Как тебя зовут?"
        end
        if streq(s, "My name is Neiro.") == 1
            return "Меня зовут Нейро."
        end
        if streq(s, "Who are you?") == 1
            return "Кто ты?"
        end
        if streq(s, "I am a small language model.") == 1
            return "Я маленькая языковая модель."
        end
        if streq(s, "How are you doing?") == 1
            return "Как ваши дела?"
        end
        if streq(s, "I am fine.") == 1
            return "У меня всё хорошо."
        end
        if streq(s, "Thank you!") == 1
            return "Спасибо!"
        end
        if streq(s, "You are welcome!") == 1
            return "Пожалуйста!"
        end
        if streq(s, "Sorry!") == 1
            return "Извини!"
        end
        if streq(s, "Yes.") == 1
            return "Да."
        end
        if streq(s, "No.") == 1
            return "Нет."
        end
        if streq(s, "Help me.") == 1
            return "Помоги мне."
        end
        if streq(s, "Of course!") == 1
            return "Конечно!"
        end
        if streq(s, "I do not understand.") == 1
            return "Я не понимаю."
        end
        if streq(s, "Please repeat.") == 1
            return "Повтори, пожалуйста."
        end
        if streq(s, "Speak slowly.") == 1
            return "Говори медленнее."
        end
        if streq(s, "What is this?") == 1
            return "Что это?"
        end
        if streq(s, "Where is the library?") == 1
            return "Где библиотека?"
        end
        if streq(s, "How much does it cost?") == 1
            return "Сколько это стоит?"
        end
        if streq(s, "How is the weather?") == 1
            return "Как погода?"
        end
        if streq(s, "Today is sunny and warm.") == 1
            return "Сегодня солнечно и тепло."
        end
        if streq(s, "I love books.") == 1
            return "Я люблю книги."
        end
        if streq(s, "I like to learn.") == 1
            return "Мне нравится учиться."
        end
        if streq(s, "We are friends.") == 1
            return "Мы дружим."
        end
        if streq(s, "Let us work together.") == 1
            return "Давай работать вместе."
        end
        if streq(s, "What are you doing?") == 1
            return "Что ты делаешь?"
        end
        if streq(s, "I am talking to you.") == 1
            return "Я разговариваю с тобой."
        end
        if streq(s, "How old are you?") == 1
            return "Сколько тебе лет?"
        end
        if streq(s, "I am still learning.") == 1
            return "Я только учусь."
        end
        if streq(s, "This is interesting.") == 1
            return "Это интересно."
        end
        if streq(s, "I agree.") == 1
            return "Я согласен."
        end
        if streq(s, "I do not know.") == 1
            return "Не знаю."
        end
        if streq(s, "Where am I?") == 1
            return "Где я?"
        end
        if streq(s, "When will we start?") == 1
            return "Когда мы начнём?"
        end
        if streq(s, "Why?") == 1
            return "Почему?"
        end
        if streq(s, "Because!") == 1
            return "Потому что!"
        end
        if streq(s, "one") == 1
            return "один"
        end
        if streq(s, "two") == 1
            return "два"
        end
        if streq(s, "three") == 1
            return "три"
        end
        if streq(s, "four") == 1
            return "четыре"
        end
        if streq(s, "five") == 1
            return "пять"
        end
        if streq(s, "ten") == 1
            return "десять"
        end
        if streq(s, "one hundred") == 1
            return "сто"
        end
        if streq(s, "Monday") == 1
            return "понедельник"
        end
        if streq(s, "Tuesday") == 1
            return "вторник"
        end
        if streq(s, "Wednesday") == 1
            return "среда"
        end
        if streq(s, "Thursday") == 1
            return "четверг"
        end
        if streq(s, "Friday") == 1
            return "пятница"
        end
        if streq(s, "Saturday") == 1
            return "суббота"
        end
        if streq(s, "Sunday") == 1
            return "воскресенье"
        end
        if streq(s, "red") == 1
            return "красный"
        end
        if streq(s, "blue") == 1
            return "синий"
        end
        if streq(s, "green") == 1
            return "зелёный"
        end
        if streq(s, "big") == 1
            return "большой"
        end
        if streq(s, "small") == 1
            return "маленький"
        end
        if streq(s, "good") == 1
            return "хороший"
        end
        if streq(s, "bad") == 1
            return "плохой"
        end
        if streq(s, "fast") == 1
            return "быстро"
        end
        if streq(s, "slow") == 1
            return "медленно"
        end
        if streq(s, "house") == 1
            return "дом"
        end
        if streq(s, "book") == 1
            return "книга"
        end
        if streq(s, "school") == 1
            return "школа"
        end
        if streq(s, "teacher") == 1
            return "учитель"
        end
        if streq(s, "student") == 1
            return "студент"
        end
        if streq(s, "friend") == 1
            return "друг"
        end
        if streq(s, "work") == 1
            return "работа"
        end
        if streq(s, "time") == 1
            return "время"
        end
        if streq(s, "day") == 1
            return "день"
        end
        if streq(s, "year") == 1
            return "год"
        end
        if streq(s, "water") == 1
            return "вода"
        end
        if streq(s, "fire") == 1
            return "огонь"
        end
        if streq(s, "sun") == 1
            return "солнце"
        end
        if streq(s, "moon") == 1
            return "луна"
        end
        if streq(s, "What is mathematics?") == 1
            return "Что такое математика?"
        end
        if streq(s, "Mathematics is the science of numbers.") == 1
            return "Математика - наука о числах."
        end
        if streq(s, "What is a number?") == 1
            return "Что такое число?"
        end
        if streq(s, "A number is a quantity.") == 1
            return "Число - это количество."
        end
        if streq(s, "Addition") == 1
            return "Сложение"
        end
        if streq(s, "Subtraction") == 1
            return "Вычитание"
        end
        if streq(s, "Multiplication") == 1
            return "Умножение"
        end
        if streq(s, "Division") == 1
            return "Деление"
        end
        if streq(s, "What is a derivative?") == 1
            return "Что такое производная?"
        end
        if streq(s, "The derivative is the rate of change.") == 1
            return "Производная - скорость изменения."
        end
        if streq(s, "What is an integral?") == 1
            return "Что такое интеграл?"
        end
        if streq(s, "The integral is the area under the curve.") == 1
            return "Интеграл - площадь под кривой."
        end
        if streq(s, "What is a limit?") == 1
            return "Что такое предел?"
        end
        if streq(s, "A limit is the value a function approaches.") == 1
            return "Предел - значение, к которому стремится функция."
        end
        if streq(s, "What is an algorithm?") == 1
            return "Что такое алгоритм?"
        end
        if streq(s, "An algorithm is a sequence of steps.") == 1
            return "Алгоритм - последовательность шагов."
        end
        if streq(s, "GCD is the greatest common divisor.") == 1
            return "НОД - наибольший общий делитель."
        end
        if streq(s, "The gradient is a vector of partial derivatives.") == 1
            return "Градиент - вектор частных производных."
        end
        if streq(s, "A series is the sum of an infinite sequence.") == 1
            return "Ряд - сумма бесконечной последовательности."
        end
        if streq(s, "Solve the equation.") == 1
            return "Реши уравнение."
        end
        if streq(s, "Find the derivative.") == 1
            return "Найди производную."
        end
        if streq(s, "Compute the integral.") == 1
            return "Вычисли интеграл."
        end
        if streq(s, "Prove the theorem.") == 1
            return "Докажи теорему."
        end
        if streq(s, "The answer is correct.") == 1
            return "Ответ правильный."
        end
        if streq(s, "The answer is wrong.") == 1
            return "Ответ неверный."
        end
    end
    return ""
end

func math_solve(prompt)
    let q = prompt
    let more = 1
    while more == 1
        let n = slen(q)
        let cut = 0
        if n > 0
            if schr(q, n - 1) == 61
                let cut = 1
            end
            if schr(q, n - 1) == 63
                let cut = 1
            end
        end
        if cut == 1
            let q = substr(q, 0, n - 1)
        else
            let more = 0
        end
    end
    let q = math_trim(q)

    # --- расширение: базовая/высшая математика и дискретные структуры -------
    # Все ветки детерминированы; неподдерживаемый ввод даёт "" и fallback на LM.

    # НОД / НОК двух целых (gcd — ядерный builtin).
    if strfind(q, "gcd(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        let g = gcd(at(v, 0, 0), at(v, 0, 1))
        if g > 0
            return itos(g)
        end
    end
    if strfind(q, "lcm(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        let g = gcd(at(v, 0, 0), at(v, 0, 1))
        if g > 0
            return itos(at(v, 0, 0) / g * at(v, 0, 1))
        end
    end

    # Факториал: 5! = 120. Только цифры слева — «Пока!» не число.
    if slen(q) > 1
        if schr(q, slen(q) - 1) == 33
            let base = math_trim(substr(q, 0, slen(q) - 1))
            if math_is_uint(base) == 1
                let f = math_factorial(math_int(base))
                if f >= 0
                    return itos(f)
                end
            end
        end
    end

    # Числа Фибоначчи: fib(10) = 55.
    if strfind(q, "fib(") == 0
        let f = math_fib(math_int(math_between(q, "(", ")")))
        if f >= 0
            return itos(f)
        end
    end

    # Квадратное уравнение с целыми корнями: roots(x^2-5x+6) = 2,3.
    if strfind(q, "roots(x^2-") == 0
        let rest = substr(q, 10, slen(q) - 10)
        let px = strfind(rest, "x+")
        if px >= 0
            let s = math_int(substr(rest, 0, px))
            let p = math_int(substr(rest, px + 2, slen(rest) - px - 3))
            let r = 1
            while r <= 12
                let r2 = s - r
                if r2 > 0
                    if r * r2 == p
                        return strcat(itos(r), strcat(",", itos(r2)))
                    end
                end
                let r = r + 1
            end
        end
    end

    # --- v0.4: физика (точные расчёты по формулам из physics.core.txt)
    # Аргументы позиционные, порядок зафиксирован в models/neiromantik/PHYSICS.md.
    if strfind(q, "Fma(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return math_fmt(at(v, 0, 0) * at(v, 0, 1))
    end
    if strfind(q, "vst(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        if at(v, 0, 1) != 0
            return math_fmt(at(v, 0, 0) / at(v, 0, 1))
        end
    end
    if strfind(q, "Ekmv(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return math_fmt(at(v, 0, 0) * at(v, 0, 1) * at(v, 0, 1) / 2)
    end
    if strfind(q, "Epmgh(") == 0
        let v = math_triplet_comma(math_between(q, "(", ")"))
        return math_fmt(at(v, 0, 0) * at(v, 0, 1) * at(v, 0, 2))
    end
    if strfind(q, "PFs(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return math_fmt(at(v, 0, 0) * at(v, 0, 1))
    end
    if strfind(q, "Nt(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        if at(v, 0, 1) != 0
            return math_fmt(at(v, 0, 0) / at(v, 0, 1))
        end
    end
    if strfind(q, "PFS(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        if at(v, 0, 1) != 0
            return math_fmt(at(v, 0, 0) / at(v, 0, 1))
        end
    end
    if strfind(q, "UIR(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return math_fmt(at(v, 0, 0) * at(v, 0, 1))
    end
    if strfind(q, "RUI(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        if at(v, 0, 1) != 0
            return math_fmt(at(v, 0, 0) / at(v, 0, 1))
        end
    end
    if strfind(q, "QcmT(") == 0
        let v = math_triplet_comma(math_between(q, "(", ")"))
        return math_fmt(at(v, 0, 0) * at(v, 0, 1) * at(v, 0, 2))
    end
    if strfind(q, "Wmg(") == 0
        let v = math_pair_comma(math_between(q, "(", ")"))
        return math_fmt(at(v, 0, 0) * at(v, 0, 1))
    end
    if strfind(q, "Imvt(") == 0
        let v = math_triplet_comma(math_between(q, "(", ")"))
        if at(v, 0, 2) != 0
            return math_fmt(at(v, 0, 0) * at(v, 0, 1) / at(v, 0, 2))
        end
    end

    # --- v0.2: математический анализ (табличные производные/интегралы/пределы)
    # Ветки идут ДО общих правил степеней и тригонометрии, чтобы не перехватить
    # выражение раньше времени. Неподдерживаемый ввод даёт "" и fallback на LM.
    if strfind(q, "d/dx sin(x)") == 0
        return "cos(x)"
    end
    if strfind(q, "d/dx cos(x)") == 0
        return "-sin(x)"
    end
    if strfind(q, "d/dx exp(x)") == 0
        return "exp(x)"
    end
    if strfind(q, "d/dx ln(x)") == 0
        return "1/x"
    end
    if strfind(q, "int 1/x dx") == 0
        return "ln(x)+C"
    end
    if strfind(q, "int exp(x) dx") == 0
        return "exp(x)+C"
    end
    if strfind(q, "int sin(x) dx") == 0
        return "-cos(x)+C"
    end
    if strfind(q, "int cos(x) dx") == 0
        return "sin(x)+C"
    end
    if strfind(q, "lim(x->0) sin(x)/x") == 0
        return "1"
    end
    if strfind(q, "lim(x->0) (1+x)^(1/x)") == 0
        return "e"
    end
    if strfind(q, "lim(n->inf) (1+1/n)^n") == 0
        return "e"
    end

    # 3: производная d/dx [k]x^n = k*n*x^(n-1)
    if strfind(q, "d/dx") >= 0
        let p = strfind(q, "x^")
        if p >= 0
            let power = math_int(substr(q, p + 2, slen(q) - p - 2))
            let left = math_trim(substr(q, 4, p - 4))
            let coef = 1
            if slen(left) > 0
                let coef = math_int(left)
            end
            let k = coef * power
            if k == 1
                return strcat("x^", itos(power - 1))
            end
            return strcat(strcat(itos(k), "x^"), itos(power - 1))
        end
    end

    # 4: интеграл int [k]x^n dx = k*x^(n+1)/(n+1)
    if strfind(q, "int ") == 0
        if strfind(q, " dx") >= 0
            let p = strfind(q, "x^")
            let e = strfind(q, " dx")
            let power = math_int(substr(q, p + 2, e - p - 2))
            let left = math_trim(substr(q, 4, p - 4))
            let coef = 1
            if slen(left) > 0
                let coef = math_int(left)
            end
            let m = power + 1
            if coef == 1
                return strcat(strcat("x^", itos(m)), strcat("/", itos(m)))
            end
            if coef % m == 0
                if coef / m == 1
                    return strcat("x^", itos(m))
                end
                return strcat(itos(coef / m), strcat("x^", itos(m)))
            end
            return strcat(math_fmt(coef / m), strcat("x^", itos(m)))
        end
    end

    # 5: логарифмы и табличная тригонометрия. Аргумент обязан быть числом:
    # иначе «sin(x)» и вопросы про sin(x) давали бессмысленный ноль.
    if strfind(q, "log(") == 0
        let arg = math_between(q, "(", ")")
        if math_is_uint(arg) == 1
            let x = math_int(arg)
            let d = 0
            while x >= 10
                let x = floor(x / 10)
                let d = d + 1
            end
            return itos(d)
        end
    end
    if strfind(q, "sqrt(") == 0
        let arg = math_between(q, "(", ")")
        if math_is_uint(arg) == 1
            let x = math_int(arg)
            let r = 0
            while (r + 1) * (r + 1) <= x
                let r = r + 1
            end
            return itos(r)
        end
    end
    if strfind(q, "cos(") >= 0
        let arg = math_between(q, "(", ")")
        if math_is_int(arg) == 1
            let x = math_int(arg)
            if x == 0
                return "1"
            end
            if x == 180
                return "-1"
            end
            return "0"
        end
    end
    if strfind(q, "sin(") >= 0
        let arg = math_between(q, "(", ")")
        if math_is_int(arg) == 1
            let x = math_int(arg)
            if x == 90
                return "1"
            end
            if x == 270
                return "-1"
            end
            return "0"
        end
    end

    # 9: предел lim(x->c) k*x = k*c
    if strfind(q, "lim(x->") == 0
        let a = strfind(q, "->") + 2
        let b = strfind(q, ")")
        let c = math_int(substr(q, a, b - a))
        let rest = substr(q, b + 1, slen(q) - b - 1)
        let k = math_int(substr(rest, 0, slen(rest) - 1))
        return itos(k * c)
    end

    # 10: детерминант 2x2, общий случай |a b;c d| = a*d - b*c
    if slen(q) > 0
        if schr(q, 0) == 124
            let p = strfind(q, ";")
            if p >= 0
                let row1 = math_pair_space(substr(q, 1, p - 1))
                let row2 = math_pair_space(substr(q, p + 1, slen(q) - p - 2))
                return itos(at(row1, 0, 0) * at(row2, 0, 1) - at(row1, 0, 1) * at(row2, 0, 0))
            end
        end
    end

    # 11: среднее арифметическое
    if strfind(q, "avg(") == 0
        let inside = math_between(q, "(", ")")
        let sum = 0
        let cnt = 0
        let start = 0
        let more = 1
        while more == 1
            let rest = substr(inside, start, slen(inside) - start)
            let p = strfind(rest, ",")
            if p < 0
                let sum = sum + math_int(rest)
                let cnt = cnt + 1
                let more = 0
            else
                let sum = sum + math_int(substr(rest, 0, p))
                let cnt = cnt + 1
                let start = start + p + 1
            end
        end
        return math_fmt(sum / cnt)
    end

    # 7: проценты
    if strfind(q, "% of ") >= 0
        let p = strfind(q, "% of ")
        let percent = math_int(substr(q, 0, p))
        let base = math_int(substr(q, p + 5, slen(q) - p - 5))
        return math_fmt(base * percent / 100)
    end

    # 6: линейное уравнение k*x = v
    if strfind(q, " x") >= 0
        let eq = strfind(q, "=")
        if eq >= 0
            let left = substr(q, 0, eq)
            let rest = substr(q, eq + 1, slen(q) - eq - 1)
            let px = strfind(rest, " x")
            if px >= 0
                let v = math_int(substr(rest, 0, px))
                let k = math_int(substr(left, 0, slen(left) - 1))
                return itos(v / k)
            end
        end
    end

    # 8: дроби с общим знаменателем, сокращение через ядерный gcd()
    let plus = strfind(q, "+")
    let slash = strfind(q, "/")
    if plus >= 0
        if slash >= 0
            if slash < plus
                let rslash = strfind(substr(q, plus + 1, slen(q) - plus - 1), "/")
                if rslash >= 0
                    let a = math_int(substr(q, 0, slash))
                    let d1 = math_int(substr(q, slash + 1, plus - slash - 1))
                    let b = math_int(substr(q, plus + 1, rslash))
                    let d2 = math_int(substr(q, plus + rslash + 2, slen(q) - plus - rslash - 2))
                    let nu = a * d2 + b * d1
                    let de = d1 * d2
                    let g = gcd(nu, de)
                    if g > 1
                        let nu = nu / g
                        let de = de / g
                    end
                    return strcat(strcat(itos(nu), "/"), itos(de))
                end
            end
        end
    end

    # 0–2, 12–14: арифметические выражения целиком — приоритеты, скобки,
    # унарный минус, цепочки, правоассоциативная ^ (mx_expr выше).
    # Неподдерживаемый ввод/ошибка → "" → fallback на LM.
    let r = mx_expr(q, 0, 0)
    if at(r, 0, 1) >= 0
        let p = mx_skip(q, at(r, 0, 1))
        if p >= slen(q)
            let v = at(r, 0, 0)
            if v == floor(v)
                return itos(v)
            end
            return math_fmt(v)
        end
    end
    return ""
end

let out_dir = "kokan/weights/neiromantik"
let prompt = "neiro"
let steps = 40
let temp = 0
let topk = 0
let topp = 0
let rep = 0
let rep_window = 8
let math_tool = 0
let stop_nl = 0
if argc() >= 1
    let out_dir = arg(0)
end
if argc() >= 2
    let prompt = arg(1)
end
if argc() >= 3
    let steps = tonum(arg(2))
end
if argc() >= 4
    let temp = tonum(arg(3))
end
if argc() >= 5
    let topk = tonum(arg(4))
end
if argc() >= 6
    let topp = tonum(arg(5))
end
if argc() >= 7
    let sseed = tonum(arg(6))
    if sseed >= 0
        seed(sseed)
    end
end
if argc() >= 8
    let rep = tonum(arg(7))
    if rep < 0
        let rep = 0
    end
end
if argc() >= 9
    let rep_window = tonum(arg(8))
    if rep_window < 1
        let rep_window = 1
    end
end
if argc() >= 10
    if tonum(arg(9)) == 1
        let math_tool = 1
    end
end
if argc() >= 11
    if tonum(arg(10)) == 1
        let stop_nl = 1
    end
end

# tools/generated: adv_solve — сложные русские диалоги (философия, математика,
# наука, рефлексия). Таблица читается из models/neiromantik/dialog_advanced.core.txt;
# 9 пересечений со специализированными tool-ветками остаются за ними, LM — fallback.
func adv_solve(prompt)
    let q = math_trim(prompt)
    let key = strcat(strcat(chr(10), q), chr(10))
    let raw = read_text("models/neiromantik/dialog_advanced.core.txt")
    let tab = chr(10)
    let ans = chr(10)
    let line = ""
    let is_q = 1
    let i = 0
    while i < slen(raw)
        let c = schr(raw, i)
        if c == 10
            if slen(line) > 0
                if schr(line, 0) != 35
                    if is_q == 1
                        let tab = strcat(strcat(tab, line), chr(10))
                        let is_q = 0
                    else
                        let ans = strcat(strcat(strcat(ans, " "), line), chr(10))
                        let is_q = 1
                    end
                end
            end
            let line = ""
        else
            let line = strcat(line, chr(c))
        end
        let i = i + 1
    end
    let pos = strfind(tab, key)
    if pos < 0
        return ""
    end
    let idx = 0
    let i = 0
    while i < pos + 1
        if schr(tab, i) == 10
            let idx = idx + 1
        end
        let i = i + 1
    end
    let idx = idx - 1
    let cnt = 0
    let out = ""
    let i = 0
    while i < slen(ans)
        if schr(ans, i) == 10
            let cnt = cnt + 1
        else
            if cnt == idx + 1
                let out = strcat(out, chr(schr(ans, i)))
            end
        end
        let i = i + 1
    end
    return out
end
# быстрый путь: веса не загружаются, если нативный tool распознал
# программирование, механику, теорию игр, речь, социологию, логику,
# перевод или математическую задачу.
let pg = prog_solve(prompt)
if slen(pg) > 0
    print strcat(prompt, pg)
    exit(0)
end
let lc = lang_solve(prompt)
if slen(lc) > 0
    print strcat(prompt, lc)
    exit(0)
end
let mh = mech_solve(prompt)
if slen(mh) > 0
    print strcat(prompt, mh)
    exit(0)
end
let gm = gamete_solve(prompt)
if slen(gm) > 0
    print strcat(prompt, gm)
    exit(0)
end
let or = oratio_solve(prompt)
if slen(or) > 0
    print strcat(prompt, or)
    exit(0)
end
let sc = soc_solve(prompt)
if slen(sc) > 0
    print strcat(prompt, sc)
    exit(0)
end
let lg = logic_solve(prompt)
if slen(lg) > 0
    print strcat(prompt, lg)
    exit(0)
end
let tr = enru_solve(prompt)
if slen(tr) > 0
    print strcat(prompt, tr)
    exit(0)
end
if math_tool == 1
    let answer = math_solve(prompt)
    if slen(answer) > 0
        print strcat(prompt, answer)
        exit(0)
    end
end

# Сложные русские диалоги: точные ответы из dialog_advanced.core.txt.
# Вызывается после всех специализированных tool-веток, поэтому пересекающиеся
# вопросы ("Что такое функция?" и др.) сохраняют свои прежние ответы.
let av = adv_solve(prompt)
if slen(av) > 0
    print strcat(prompt, av)
    exit(0)
end

let vocab = read_text(strcat(out_dir, "/vocab.txt"))
let V = slen(vocab)
let We = load(strcat(out_dir, "/We.nrw"))
let Pp = load(strcat(out_dir, "/Pp.nrw"))
let Wq1 = load(strcat(out_dir, "/Wq1.nrw"))
let Wk1 = load(strcat(out_dir, "/Wk1.nrw"))
let Wv1 = load(strcat(out_dir, "/Wv1.nrw"))
let Wo1 = load(strcat(out_dir, "/Wo1.nrw"))
let Wf1a = load(strcat(out_dir, "/Wf1a.nrw"))
let Wf1b = load(strcat(out_dir, "/Wf1b.nrw"))
let Wq2 = load(strcat(out_dir, "/Wq2.nrw"))
let Wk2 = load(strcat(out_dir, "/Wk2.nrw"))
let Wv2 = load(strcat(out_dir, "/Wv2.nrw"))
let Wo2 = load(strcat(out_dir, "/Wo2.nrw"))
let Wf2a = load(strcat(out_dir, "/Wf2a.nrw"))
let Wf2b = load(strcat(out_dir, "/Wf2b.nrw"))
let Wh = load(strcat(out_dir, "/Wh.nrw"))
let T = rows(Pp)
let D = cols(Pp)
let sc = 1 / sqrt(D)

let out = prompt
# В диалоговом корпусе после реплики пользователя идёт '\n', затем ответ.
# Если stopped на первом '\n', ответ никогда не начнётся — поэтому сидируем
# разделитель сразу и останавливаемся на следующей новой строке.
if stop_nl == 1
    let nl = chr(10)
    if slen(prompt) == 0
        let out = nl
    else
        if schr(prompt, slen(prompt) - 1) != 10
            let out = strcat(out, nl)
        end
    end
end
let s = 0
while s < steps
    let n = slen(out)
    let start = 0
    if n > T
        let start = n - T
    end
    let ctxn = n - start
    let X = zeros(T, V)
    let i = 0
    while i < T
        let src = start + i
        if src < n
            let ci = index_of(vocab, schr(out, src))
            let X = setat(X, i, ci, 1)
        end
        let i = i + 1
    end

    let E = addm(matmul(X, We), Pp)
    let Q = matmul(E, Wq1)
    let K = matmul(E, Wk1)
    let Vv = matmul(E, Wv1)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(causal_mask(S, T))
    let C = matmul(A, Vv)
    let H = addm(E, matmul(C, Wo1))
    let F = matmul(relu(matmul(H, Wf1a)), Wf1b)
    let H = addm(H, F)
    let Q = matmul(H, Wq2)
    let K = matmul(H, Wk2)
    let Vv = matmul(H, Wv2)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(causal_mask(S, T))
    let C = matmul(A, Vv)
    let H = addm(H, matmul(C, Wo2))
    let F = matmul(relu(matmul(H, Wf2a)), Wf2b)
    let H = addm(H, F)
    let Z = matmul(H, Wh)

    let last = ctxn - 1
    if last < 0
        let last = 0
    end
    if rep > 0
        let rs = n - rep_window
        if rs < 0
            let rs = 0
        end
        let ri = rs
        while ri < n
            let ci = index_of(vocab, schr(out, ri))
            let Z = setat(Z, last, ci, at(Z, last, ci) - rep)
            let ri = ri + 1
        end
    end
    let Pr = softmax(Z)

    let pred = sample_from_probs(Pr, last, V, temp, topk, topp)
    let ch = schr(vocab, pred)
    if stop_nl == 1
        if ch == 10
            break
        end
    end
    let out = strcat(out, chr(ch))
    let s = s + 1
end
print out
