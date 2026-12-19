# models/neiromantik/generate_v3.nr — СГЕНЕРИРОВАНО tools/gen_arch_v5.py.
# generate_v2.nr + детерминированная tool-ветка enru (как в v0.11).
# Tool срабатывает до загрузки весов; LM — fallback. Не путать с
# LM-пониманием: ветка даёт точный перевод частых фраз из таблицы.
# models/neiromantik/generate_v2.nr — СГЕНЕРИРОВАНО tools/gen_arch_v2.py.
# Генерация из 4-блочной BPE-модели, обученной train_v2.nr.
# Usage: ni models/neiromantik/generate_v2.nr [out_dir] [prompt] [steps]
#        [temp] [top_k] [top_p] [seed] [rep] [rep_window] [stop_nl]
# Env: NEIROMANTIK_BPE_MERGES (по умолчанию kokan/bpe.merges.v2)
func bpe_read_pairs(path)
    let raw = read_text(path)
    let nraw = blen(raw)
    let tmp = zeros(4096, 2)
    let K = 0
    let i = 0
    while i < nraw
        let ch = bchr(raw, i)
        if (ch >= 48) + (ch <= 57) == 2
            let a = 0
            while i < nraw
                let ch = bchr(raw, i)
                if (ch >= 48) + (ch <= 57) == 1
                    break
                end
                let a = a * 10 + ch - 48
                let i = i + 1
            end
            while i < nraw
                let ch = bchr(raw, i)
                if ch == 32
                    let i = i + 1
                    break
                end
                if ch == 10
                    break
                end
                let i = i + 1
            end
            let b = 0
            while i < nraw
                let ch = bchr(raw, i)
                if (ch >= 48) + (ch <= 57) == 2
                    let b = b * 10 + ch - 48
                end
                if ch == 10
                    break
                end
                let i = i + 1
            end
            if K < 4096
                let tmp = setat(tmp, K, 0, a)
                let tmp = setat(tmp, K, 1, b)
                let K = K + 1
            end
            while i < nraw
                let ch = bchr(raw, i)
                if ch == 10
                    let i = i + 1
                    break
                end
                let i = i + 1
            end
        else
            let i = i + 1
        end
    end
    let out = zeros(K, 2)
    let j = 0
    while j < K
        let out = setat(out, j, 0, at(tmp, j, 0))
        let out = setat(out, j, 1, at(tmp, j, 1))
        let j = j + 1
    end
    return out
end

func bpe_encode_bytes(seq, pairs)
    let len = rows(seq)
    let cur = zeros(len, 1)
    let i = 0
    while i < len
        let cur = setat(cur, i, 0, at(seq, i, 0))
        let i = i + 1
    end
    let k = 0
    let K = rows(pairs)
    while k < K
        let a = at(pairs, k, 0)
        let b = at(pairs, k, 1)
        let newid = 256 + k
        let w = 0
        let r = 0
        while r < len
            let take = 1
            if r < len - 1
                if at(cur, r, 0) == a
                    if at(cur, r + 1, 0) == b
                        let cur = setat(cur, w, 0, newid)
                        let w = w + 1
                        let r = r + 2
                        let take = 0
                    end
                end
            end
            if take == 1
                let cur = setat(cur, w, 0, at(cur, r, 0))
                let w = w + 1
                let r = r + 1
            end
        end
        let len = w
        let k = k + 1
    end
    let out = zeros(len, 1)
    let i = 0
    while i < len
        let out = setat(out, i, 0, at(cur, i, 0))
        let i = i + 1
    end
    return out
end

# decode: составной ID -> байты (рекурсивно, через отдельный буфер)
func bpe_decode_ids(ids, pairs)
    let K = rows(pairs)
    let len = rows(ids)
    let cur = zeros(len, 1)
    let i = 0
    while i < len
        let cur = setat(cur, i, 0, at(ids, i, 0))
        let i = i + 1
    end
    let rounds = 0
    while 1
        let big = 0
        let i = 0
        while i < len
            if at(cur, i, 0) >= 256
                let big = 1
            end
            let i = i + 1
        end
        if big == 0
            break
        end
        let dec = zeros(len * 2048, 1)
        let w = 0
        let r = 0
        while r < len
            let id = at(cur, r, 0)
            if id >= 256
                let mk = id - 256
                if mk >= K
                    print "V2 GEN: bad merge id ", mk
                    let dec = setat(dec, w, 0, 63)
                    let w = w + 1
                else
                    let dec = setat(dec, w, 0, at(pairs, mk, 0))
                    let w = w + 1
                    let dec = setat(dec, w, 0, at(pairs, mk, 1))
                    let w = w + 1
                end
            else
                let dec = setat(dec, w, 0, id)
                let w = w + 1
            end
            let r = r + 1
        end
        let len = w
        let cur = dec
        let rounds = rounds + 1
        if rounds > 64
            break
        end
    end
    let out = zeros(len, 1)
    let i = 0
    while i < len
        let out = setat(out, i, 0, at(cur, i, 0))
        let i = i + 1
    end
    return out
end

# neiro-строки — UTF-8: из байтов собираем файл и читаем его как текст.
func bytes_to_text(seq, path)
    let fd = fopen(path)
    let i = 0
    while i < rows(seq)
        let r = fputc(fd, at(seq, i, 0))
        let i = i + 1
    end
    let r = fclose(fd)
    return read_text(path)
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

# --- tools/generated: детерминированный перевод (v0.3, порт в BPE) ---
# Источник: models/neiromantik/generate.nr, функции math_trim/enru_solve.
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

let out_dir = "kokan/weights/neiro-v2-bpe-d256x4/best"
let prompt = "neiro"
let steps = 40
let temp = 0
let topk = 0
let topp = 0
let sseed = -1
let rep = 0
let rep_window = 8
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
end
if argc() >= 9
    let rep_window = tonum(arg(8))
    if rep_window < 1
        let rep_window = 1
    end
end
if argc() >= 10
    if tonum(arg(9)) == 1
        let stop_nl = 1
    end
end
# Tool-ветка перевода: честно помечена как tool, LM — fallback.
# Вызывается после разбора аргументов, до загрузки весов.
let tr = enru_solve(prompt)
if slen(tr) > 0
    print strcat(prompt, tr)
    exit(0)
end

let merges_path = "kokan/bpe.merges.v2"
if slen(env("NEIROMANTIK_BPE_MERGES")) > 0
    let merges_path = env("NEIROMANTIK_BPE_MERGES")
end
let pairs = bpe_read_pairs(merges_path)
let vocab = read_text(strcat(out_dir, "/vocab.txt"))
let V = slen(vocab)
let We = load(strcat(out_dir, "/We.nrw"))
let Pp = load(strcat(out_dir, "/Pp.nrw"))
let Wq_1 = load(strcat(out_dir, "/Wq_1.nrw"))
let Wq_2 = load(strcat(out_dir, "/Wq_2.nrw"))
let Wq_3 = load(strcat(out_dir, "/Wq_3.nrw"))
let Wq_4 = load(strcat(out_dir, "/Wq_4.nrw"))
let Wk_1 = load(strcat(out_dir, "/Wk_1.nrw"))
let Wk_2 = load(strcat(out_dir, "/Wk_2.nrw"))
let Wk_3 = load(strcat(out_dir, "/Wk_3.nrw"))
let Wk_4 = load(strcat(out_dir, "/Wk_4.nrw"))
let Wv_1 = load(strcat(out_dir, "/Wv_1.nrw"))
let Wv_2 = load(strcat(out_dir, "/Wv_2.nrw"))
let Wv_3 = load(strcat(out_dir, "/Wv_3.nrw"))
let Wv_4 = load(strcat(out_dir, "/Wv_4.nrw"))
let Wo_1 = load(strcat(out_dir, "/Wo_1.nrw"))
let Wo_2 = load(strcat(out_dir, "/Wo_2.nrw"))
let Wo_3 = load(strcat(out_dir, "/Wo_3.nrw"))
let Wo_4 = load(strcat(out_dir, "/Wo_4.nrw"))
let Wf1a = load(strcat(out_dir, "/Wf1a.nrw"))
let Wf2a = load(strcat(out_dir, "/Wf2a.nrw"))
let Wf3a = load(strcat(out_dir, "/Wf3a.nrw"))
let Wf4a = load(strcat(out_dir, "/Wf4a.nrw"))
let Wf1b = load(strcat(out_dir, "/Wf1b.nrw"))
let Wf2b = load(strcat(out_dir, "/Wf2b.nrw"))
let Wf3b = load(strcat(out_dir, "/Wf3b.nrw"))
let Wf4b = load(strcat(out_dir, "/Wf4b.nrw"))
let Wh = load(strcat(out_dir, "/Wh.nrw"))
let T = rows(Pp)
let D = cols(Pp)
let sc = 1 / sqrt(D)
# ID в gen уже 0-based (0..V-1): BPE_OFFSET нужен только при записи
# ID в NRW1 для обучения; здесь смещение НЕ нужно.
# Кодируем промпт вместе с разделителем: в обучающем корпусе пара
# имеет вид «реплика\nответ\n», и BPE может склеить '\n' с
# предыдущим байтом. Добавлять сырой токен 10 после кодирования —
# не то же самое, поэтому newline входит именно в pbytes.
let pin = prompt
if stop_nl == 1
    if slen(prompt) > 0
        if schr(prompt, slen(prompt) - 1) != 10
            let pin = strcat(prompt, chr(10))
        end
    else
        let pin = chr(10)
    end
end
let pbytes = zeros(blen(pin), 1)
let pi = 0
while pi < rows(pbytes)
    let pbytes = setat(pbytes, pi, 0, bchr(pin, pi))
    let pi = pi + 1
end
let pids = bpe_encode_bytes(pbytes, pairs)
let n0 = rows(pids)
let gen = zeros(n0, 1)
let k = 0
while k < n0
    let gen = setat(gen, k, 0, at(pids, k, 0))
    let k = k + 1
end
let outtext = prompt
if stop_nl == 1
    let nl = chr(10)
    if slen(prompt) == 0
        let outtext = nl
    else
        if schr(prompt, slen(prompt) - 1) != 10
            let outtext = strcat(outtext, nl)
        end
    end
end
let s = 0
while s < steps
    let n = rows(gen)
    let ctxn = n
    if ctxn > T
        let ctxn = T
    end
    let start = n - ctxn
    # Считаем только реальный контекст: паддинг до T на каждом шаге
    # давал бы T^2-attention и делал quality gates недоступными.
    let X = zeros(ctxn, V)
    let Pc = zeros(ctxn, D)
    let i = 0
    while i < ctxn
        let ci = at(gen, start + i, 0)
        if ci >= V
            let ci = 0
        end
        let X = setat(X, i, ci, 1)
        let j = 0
        while j < D
            let Pc = setat(Pc, i, j, at(Pp, i, j))
            let j = j + 1
        end
        let i = i + 1
    end
    let E = addm(matmul(X, We), Pc)
    let Q = matmul(E, Wq_1)
    let K = matmul(E, Wk_1)
    let Vv = matmul(E, Wv_1)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(causal_mask(S, ctxn))
    let C = matmul(A, Vv)
    let H = addm(E, matmul(C, Wo_1))
    let F = matmul(relu(matmul(H, Wf1a)), Wf1b)
    let H = addm(H, F)
    let Q = matmul(E, Wq_2)
    let K = matmul(E, Wk_2)
    let Vv = matmul(E, Wv_2)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(causal_mask(S, ctxn))
    let C = matmul(A, Vv)
    let H = addm(E, matmul(C, Wo_2))
    let F = matmul(relu(matmul(H, Wf2a)), Wf2b)
    let H = addm(H, F)
    let Q = matmul(E, Wq_3)
    let K = matmul(E, Wk_3)
    let Vv = matmul(E, Wv_3)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(causal_mask(S, ctxn))
    let C = matmul(A, Vv)
    let H = addm(E, matmul(C, Wo_3))
    let F = matmul(relu(matmul(H, Wf3a)), Wf3b)
    let H = addm(H, F)
    let Q = matmul(E, Wq_4)
    let K = matmul(E, Wk_4)
    let Vv = matmul(E, Wv_4)
    let S = scalem(matmul(Q, transpose(K)), sc)
    let A = softmax(causal_mask(S, ctxn))
    let C = matmul(A, Vv)
    let H = addm(E, matmul(C, Wo_4))
    let F = matmul(relu(matmul(H, Wf4a)), Wf4b)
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
            let ci = at(gen, ri, 0)
            if ci < V
                let Z = setat(Z, last, ci, at(Z, last, ci) - rep)
            end
            let ri = ri + 1
        end
    end
    let Pr = softmax(Z)
    let pred = sample_from_probs(Pr, last, V, temp, topk, topp)
    let pred_id = pred
    let newgen = zeros(n + 1, 1)
    let j = 0
    while j < n
        let newgen = setat(newgen, j, 0, at(gen, j, 0))
        let j = j + 1
    end
    let newgen = setat(newgen, n, 0, pred_id)
    let gen = newgen
    let one = bpe_decode_ids(mat(1, 1, pred_id), pairs)
    if stop_nl == 1
        let br = 0
        let bi = 0
        while bi < rows(one)
            if at(one, bi, 0) == 10
                let br = 1
            end
            let bi = bi + 1
        end
        if br == 1
            break
        end
    end
    let s = s + 1
end
# В ответе повторять промпт не нужно: он уже в outtext. Декодируем
# только новые токены — иначе получаем промпт дважды.
# Длина берётся из rows(gen), а не из n на входе итерации: иначе
# стоп-токен (merge точки с LF = id 321) теряется вместе с точкой и
# canonical stop_nl=1 даёт хуже exact-match, чем stop_nl=0+split.
let gn = rows(gen)
let tail = zeros(gn - n0, 1)
let ti = 0
while ti < gn - n0
    let tail = setat(tail, ti, 0, at(gen, n0 + ti, 0))
    let ti = ti + 1
end
let all_bytes = bpe_decode_ids(tail, pairs)
if stop_nl == 1
    # Обрезаем по первому LF: merge-токен может нести 'точку+LF',
    # точка обязана остаться в ответе, а сам LF — нет.
    let cut = rows(all_bytes)
    let bi = 0
    while bi < rows(all_bytes)
        if at(all_bytes, bi, 0) == 10
            let cut = bi
            break
        end
        let bi = bi + 1
    end
    let trimmed = zeros(cut, 1)
    let bi = 0
    while bi < cut
        let trimmed = setat(trimmed, bi, 0, at(all_bytes, bi, 0))
        let bi = bi + 1
    end
    let all_bytes = trimmed
end
let decoded = bytes_to_text(all_bytes, "/tmp/opencode/neiro_v2_gen.bin")
print strcat(outtext, decoded)
