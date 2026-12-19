# neiromantik clean: нормализация и дедупликация корпуса (neiro-native)
# Usage: ni models/neiromantik/clean.nr [in.txt] [out.txt]
#
# Что делает:
#   - читает текст, режет на строки по '\n' (CRLF тоже понимает);
#   - обрезает пробелы/табы/CR в начале и конце строки;
#   - пустые строки сворачивает в одну (разделитель абзацев);
#   - убирает точные дубликаты строк (сравнение по целой строке, не подстроке);
#   - пишет результат в out.txt и печатает статистику.
# Смысл: ingest просто дописывает файлы, поэтому в корпусе копятся повторы,
# которые утекают из train в val (val — хвост корпуса) и завышают метрику.
# Выход по умолчанию — в kokan/ (не коммитится), исходный корпус не меняется.

let in_path = "models/neiromantik/data.txt"
let out_path = "kokan/data.clean.txt"
if argc() >= 1
    let in_path = arg(0)
end
if argc() >= 2
    let out_path = arg(1)
end

let text = read_text(in_path)
let n = slen(text)
let out = ""
let outn = chr(10)          # "\n" + out: хайстек для поиска целой строки
let cur = ""
let lines_in = 0
let kept = 0
let dups = 0
let blanks = 0
let pending_blank = 0
let nl = chr(10)

let i = 0
let done = 0
while done == 0
    let is_break = 0
    if i >= n
        let is_break = 1
        let done = 1
    else
        let cp = schr(text, i)
        if cp == 10
            let is_break = 1
        else
            if cp != 13
                let cur = strcat(cur, chr(cp))
            end
        end
    end

    if is_break == 1
        # не считать «фантомную» пустую строку после финального '\n'
        if i >= n
            if slen(cur) == 0
                let is_break = 0
            end
        end
    end

    if is_break == 1
        let lines_in = lines_in + 1
        # trim: пробелы/табы по краям
        while slen(cur) > 0
            let c0 = schr(cur, 0)
            if c0 == 32
                let cur = substr(cur, 1, slen(cur) - 1)
            else
                if c0 == 9
                    let cur = substr(cur, 1, slen(cur) - 1)
                else
                    break
                end
            end
        end
        while slen(cur) > 0
            let cl = schr(cur, slen(cur) - 1)
            if cl == 32
                let cur = substr(cur, 0, slen(cur) - 1)
            else
                if cl == 9
                    let cur = substr(cur, 0, slen(cur) - 1)
                else
                    break
                end
            end
        end
        if slen(cur) == 0
            let blanks = blanks + 1
            if kept > 0
                let pending_blank = 1
            end
        else
            let needle = strcat(strcat(nl, cur), nl)
            if strfind(outn, needle) >= 0
                let dups = dups + 1
            else
                if pending_blank == 1
                    let out = strcat(out, nl)
                    let outn = strcat(outn, nl)
                    let pending_blank = 0
                end
                let out = strcat(out, cur)
                let out = strcat(out, nl)
                let outn = strcat(outn, cur)
                let outn = strcat(outn, nl)
                let kept = kept + 1
            end
        end
        let cur = ""
    end

    let i = i + 1
end

write_text(out_path, out)
print "clean:", in_path, "->", out_path
print "clean: chars=", n, "lines=", lines_in, "kept=", kept, "dups=", dups, "blanks=", blanks, "chars_out=", slen(out)
