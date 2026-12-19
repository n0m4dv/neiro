# json.nr — тесты builtin'ов json_escape/json_get (0.6.6):
# экранирование, roundtrip, UTF-8/эмодзи, \uXXXX, суррогатные пары,
# пробелы вокруг двоеточия, отсутствие ключа/нестроковое значение -> "".
func assert(ok, name)
    if ok == 0
        print "ASSERT FAIL:", name
        let abort_m = zeros(1, 1)
        print at(abort_m, 1, 1)
    end
end
func qs(x)
    return strcat(chr(34), strcat(x, chr(34)))
end
let q = chr(34)
let bs = chr(92)
let nl = chr(10)
let tab = chr(9)
# a"b\c<nl>d<tab>e + управляющий chr(1)
let s = strcat("a", strcat(q, strcat("b", strcat(bs, strcat("c", strcat(nl, strcat("d", strcat(tab, strcat("e", chr(1))))))))))
let esc = json_escape(s)
let want = strcat("a", strcat(bs, strcat(q, strcat("b", strcat(bs, strcat(bs, strcat("c", strcat(bs, strcat("n", strcat("d", strcat(bs, strcat("t", strcat("e", strcat(bs, "u0001"))))))))))))))
assert(streq(esc, want) == 1, "escape basic")
let doc = strcat("{", strcat(qs("response"), strcat(": ", strcat(qs(esc), "}"))))
assert(streq(json_get(doc, "response"), s) == 1, "roundtrip basic")
# UTF-8 passthrough
let ru = strcat("привет ", chr(128512))
let doc2 = strcat("{", strcat(qs("r"), strcat(":", strcat(qs(json_escape(ru)), "}"))))
assert(streq(json_get(doc2, "r"), ru) == 1, "roundtrip utf8+emoji")
# \u003c (Go-экранирование <)
let lt = strcat("{", strcat(qs("r"), strcat(":", strcat(qs(strcat(bs, "u003c")), "}"))))
assert(streq(json_get(lt, "r"), "<") == 1, "u003c")
# суррогатная пара \ud83d\ude00 -> emoji
let sur = strcat(strcat(bs, "ud83d"), strcat(bs, "ude00"))
let doc3 = strcat("{", strcat(qs("r"), strcat(":", strcat(qs(sur), "}"))))
assert(streq(json_get(doc3, "r"), chr(128512)) == 1, "surrogate pair")
# одинокий суррогат -> U+FFFD
let lone = strcat("{", strcat(qs("r"), strcat(":", strcat(qs(strcat(bs, "ud83d")), "}"))))
assert(streq(json_get(lone, "r"), chr(65533)) == 1, "lone surrogate")
# пробелы/табы/переводы строк вокруг двоеточия
let ws = strcat("{", strcat(chr(9), strcat(qs("response"), strcat(" :", strcat(nl, strcat(qs("x"), "}"))))))
assert(streq(json_get(ws, "response"), "x") == 1, "whitespace")
# отсутствие ключа и нестроковое значение -> ""
assert(streq(json_get(doc, "nope"), "") == 1, "missing key")
let num = strcat("{", strcat(qs("n"), ": 5}"))
assert(streq(json_get(num, "n"), "") == 1, "non-string value")
# ключ внутри значения не должен ломать поиск (кавычки обязательны)
let tricky = strcat("{", strcat(qs("a"), strcat(": ", strcat(qs("response: fake"), strcat(", ", strcat(qs("response"), strcat(": ", strcat(qs("real"), "}"))))))))
assert(streq(json_get(tricky, "response"), "real") == 1, "key lookalike in value")
# большой реальный текст: рост арены строк, линейное время
let big = read_text("asm/ni.asm")
let bigdoc = strcat("{", strcat(qs("response"), strcat(": ", strcat(qs(json_escape(big)), "}"))))
assert(streq(json_get(bigdoc, "response"), big) == 1, "big roundtrip (ni.asm)")
print "JSON OK"