# neiro язык — компактный справочник

**Версия 0.7.0.8 «autograd»** (установлена в `./ni`, make test green).
Рабочая шпаргалка для экземпляров и людей, пишущих на neiro.
Полная спецификация: `doc/spec.md` (723 строки) — здесь дистиллят:
синтаксис, канон-рецепты, грабли из lineage. При расхождении верен spec.md.

## 1. Синтаксис за экран

```
# комментарий — до конца строки
let x = 3.14                # создать/перезаписать (переменные глобальные)
print "текст", x            # печать, аргументы через запятую
if x > 0                    # условие — любое число; 0 = ложь, остальное = истина
    print "положительное"
else
    print "не положительное"
end
while i < 10                # условие пересчитывается каждую итерацию
    let i = i + 1
    if i == 5
        break               # выход из ближайшего while
    end
end
func add(a, b)              # ИЗОЛИРОВАННАЯ область: глобалы не видны
    return a + b            # return без значения → 0
end
let s = add(2, 3)
```

- Русские синонимы (полные): `пусть`=let, `печать`=print, `если`=if,
  `иначе`=else, `пока`=while, `конец`=end, `функция`=func, `вернуть`=return,
  `стоп`=break.
- Идентификаторы: латиница и кириллица (`W1`, `матрица`, `_temp`).
- Операторы: `+ - * / % = == != < <= > >= ( ) ,`; `%` — остаток (`7 % 2 == 1`).
- Сравнение даёт `1.0`/`0.0`. Аргументы функций — слева направо.
- Числа: `1`, `2.5`, `0.001`, `1e-3`, `.5`, `-1.5e-2`.

## 2. Типы

| Тип | Форма | Заметки |
|---|---|---|
| `число` | IEEE-754 f64 | арифметика только между числами |
| `матрица` | rows×cols f64, row-major, единый блок | лимит 2^32 элементов (2^29 до 22.11.2026); preflight — `matcap()` |
| `строка` | UTF-8 | индекс = **кодовая точка**, не байт |

- `at(m,i,j)` — с нуля; `rows(m)`, `cols(m)`, `mean(m)`.
- Аргументы функции — по значению; матрицы делят блок данных
  (изменение через `setat` внутри функции видно вызывающему).
- Авто-GC нет: `freem(m)` → пул переиспользования; `gc()` — mark&sweep
  (корни: vars/ostack/стек + узлы ленты + gtab — градиенты после gc живы).

## 3. Матричные операции (частые)

**Создание:** `zeros(r,c)` · `ones(r,c)` · `random(r,c,k)` равномерно [-k,k] ·
`mat(r,c, v...)` литерал по строкам (недостающие — 0).

**Линейная алгебра:** `matmul(a,b)` (AVX2+FMA; при M≥96 и ncpu()>1 — clone-
параллелизм, результат побитово = N=1) · `transpose(a)` ·
`rowslice(a,r0,n)` строки [r0, r0+n) (0.7.0.6, лента op=15) ·
`gpumatmul(a,b)` (opt-in CUDA-демон F4.3, порт 19777/NEIRO_GPU_PORT, тот же op=1).

**Попэлементно:** `addm/subm/mulm` (broadcast `1×c` и `r×1`) · `scalem(a,k)` ·
`tanhm(a)` · `dtanhm(a)` (=1−tanh²) · `relu(x)` · `sigmoid(x)` — матрица или скаляр.

**Свёртки:** `colsum(a)`→1×c · `rowsum(a)`→r×1 · `sum(a,axis)` (0=столбцы, 1=строки) ·
`argmax(m)` плоский 0-based · `argmaxrow(m,r)`.

**Attention / лосс:** `softmax(a)` построчно · `attn(q,k,v)` / `attn(q,k,v,n)`
(scaled dot-product, tile 512, O(512·B) память; **inference-only — в ленту НЕ пишется**;
n ограничивает видимые ключи для KV-кэша) · `attn_tiled(q,k,v,mask,sc)`
(0.7.0.7, лента op=16 — **обучаемая**: маска `T×B` (0=разрешено, −1e9=запрещено),
режим B: кольцо `B=(R+1)·W`, запросы чанка `T=W`, первые `R·W` колонок свободны,
последние `W` каузальны; backward плотный — только T≤8192) ·
 `attn_causal_tiled(q,k,v,sc)` (0.7.0.8, лента op=17 — **causal-native**:
 каузальность `j<=i` имплицитна, маска НЕ материализуется; backward
 flash-пересчёт `O(512·B)+O(T·D+B·Dv)` — для T≥16384, T=16384 D=256 =
 0.64 ГБ RSS) · `crossentropy(p,y)` → **1×1** (p,y одной формы).

**Запись:** `setat(m,i,j,v)` → m. Для построения данных; градиент НЕ течёт (§8.2).

## 4. Autograd — рецепт обучения

```
tape_start()                  # очистить ленту, включить запись (≤65536 узлов/проход)
  ... forward: matmul/addm/tanhm/softmax/...   # пишутся в ленту
backward(loss, ones(1,1))     # out и dout одной формы; запись на время выкл.
let W = subm(W, scalem(grad_of(W), eta))       # градиентный шаг
```

- Пишутся в ленту: `matmul, addm, subm, mulm, scalem, tanhm, relu, sigmoid,
  transpose, colsum, rowsum, softmax, crossentropy` + `rowslice` (op=15).
- Градиенты **накапливаются** во все матрицы-входы/выходы; `grad_of(m)` — нули,
  если m не участвовала. Broadcast-входы сворачиваются автоматически
  (addm X:r×c + B:1×c → градиент B сворачивается по столбцам).
- `tape_stop()`, `tape_len()` — реентерабельный контроль.
- Численный эталон для gradcheck: `grad(f,x)`, `gradm(f,m)` (центральная
  разность, шаг 1e-5). Контракт backward: `models/neiromantik/gradcheck.nr`.

**Канон-цикл (сжато из `examples/xor.nr`, сеть 2-2-1, MSE):**

```
let X = mat(4,2, 0,0, 0,1, 1,0, 1,1)
let Y = mat(4,1, 0,1, 1,0)
seed(12345)                    # детерминизм: всегда один и тот же прогон
let W1 = random(2,2,1.0)
let B1 = zeros(1,2)
let W2 = random(2,1,1.0)
let B2 = zeros(1,1)
let eta = 0.5
let epoch = 0
while epoch < 50000
    tape_start()
    let H = tanhm(addm(matmul(X,W1), matmul(ones(4,1),B1)))  # bias broadcast 1×c
    let O = tanhm(addm(matmul(H,W2), matmul(ones(4,1),B2)))
    let E = subm(O, Y)
    let L = scalem(mulm(E,E), 1/4)          # классификация: softmax→crossentropy
    backward(L, ones(4,1))                  # CE: backward(ce, ones(1,1))
    let W1 = subm(W1, scalem(grad_of(W1), eta))
    let B1 = subm(B1, scalem(grad_of(B1), eta))
    let W2 = subm(W2, scalem(grad_of(W2), eta))
    let B2 = subm(B2, scalem(grad_of(B2), eta))
    let epoch = epoch + 1
end
```

## 5. Строки

`slen(s)` кодовые точки · `schr(s,i)` точка как код · `substr(s,start,len)` ·
`strcat(a,b)` · `strfind(hay,needle)` индекс/-1 · `strcmp(a,b)` → -1/0/1 ·
`streq(a,b)` → 1/0 · `blen(s)` байты · `bchr(s,i)` байт ·
`codepoints(s)` → slen×1 матрица кодовых точек (O(n), для циклов по тексту).
Перевод: `tostr(x)` (6 знаков) · `itos(x)` · `tonum(s)` (ошибка разбора → 0) ·
`chr(code)` символ по коду.
Русские: `склеить подстрока найти_строку сравнить_строки строки_равны
в_строку в_целое в_число символ`.
Пример: «привет» — slen=6, blen=12, schr(s,0)=1087.

## 6. Файлы, веса, JSON, состояние

- `save(m,path)` / `load(path)` — формат **NRW1**: `"NRW1" | rows:u64 |
  cols:u64 | data f64 little-endian`. Load сверяет размер файла с заголовком.
- `read_text(path)` файл целиком (fstat+mmap, без лимита) · `write_text(path,s)` ·
  `append_text(path,s)` · `readfile(path)` байты как матрица len×1 (с лимитом).
- `json_escape(s)` экранирует для вставки в JSON · `json_get(s,key)` —
  **упрощённый** извлекатор строковых полей, не парсер.
- `dump(path)` / `restore(path)` — состояние интерпретатора (NRS1: переменные + ГПСЧ).
- `fopen(path)` fd записи · `fputs/fputc/fputi/fputf/fclose(fd,…)`.
- Каталог модели: `<dir>/best/{Pp.nrw, vocab.txt, meta.txt}` (+ состояние
  оптимизатора для resume). Генерация: `./ni models/neiromantik/generate.nr
  <каталог_весов> "<prompt>" ...` (KV-кэш, пачки по 512).

## 7. Система, сеть, CLI

- `exec(cmd)` — `/bin/sh -c` с envp, код выхода · `argc()` · `arg(n)` ·
  `env(name)` · `exit(n)`.
- `ncpu()` — эффективные ядра (affinity ∩ cgroup ∩ NEIRO_NCPU, ≤64) ·
  `cpuinfo()` строка ресурсов.
- `seed(n)` детерминизм ГПСЧ · `rand()` [0,1) · `rand(k)` [0,k) · `time()` сек.
- Числа: `abs sqrt log exp pow floor ceil round min max gcd tanh` (+`лог`).
- Сеть (IPv4, DNS A, **без TLS**): `dns_a(name)` · `tcp_connect(host,port)` ·
  `tcp_listen(port)` (loopback, backlog 8) · `tcp_accept(fd)` · `tcp_send(fd,s)` ·
  `tcp_recv(fd,max)` · `tcp_close(fd)` · `http_post(host,port,path,body)`
  (без таймаута, ответ до 1 МБ).
- NAZ: `nazbuka()` · `neiro(s)`/`нейро(s)` · `unneiro(s)`/`разнейро(s)` ·
  `naz_run(s)` выполнить NAZ как .nr · `naz_exec(s)` через sh.
- `version()` · `lang()` (NEIRO_LANG) · `hint`-база внутри интерпретатора.
- CLI: `ni файл.nr арг…` · `ni version` · `ni bench` · `ni hint "задача"` ·
  `ni self` (компилятор self/nc.nr, fixed point) · `ni upgrade` ·
  `ni archive [--release]` · `ni emanations "задача"` (мост к Ollama) · `ni ui`.
- Env: `NEIRO_NCPU` · `NEIRO_LANG` · `NEIRO_GPU_PORT` · `NEIROMANTIK_MODEL_DIR`,
  `NEIROMANTIK_STEPS/TEMP/TOP_K/TOP_P/SEED`, `NEIRO_OLLAMA_PORT` (11434).

## 8. Грабли — уроки lineage (читать перед написанием)

1. **`attn` — inference-only**: в ленту не пишется, backward через неё не идёт.
   Обучаемое внимание — `attn_tiled(q,k,v,mask,sc)` (0.7.0.7, op=16): тайловый
   forward, backward плотным пересчётом из входов узла; маска `T×B`
   (0/−1e9), режим B: `B=(R+1)·W` кольцо, T=W запросов чанка. Для T≥16384 —
   `attn_causal_tiled(q,k,v,sc)` (0.7.0.8, op=17): causal имплицитен, backward
   flash-пересчёт (плотный op=16 при T=32768 = ~160 ГБ — мёртв; op=17 =
   ~1 ГБ). Вручную: `scalem(matmul(q,transpose(k)), 1/sqrt(D))` → `softmax`
   → `matmul(S,v)` (всё в ленте; O(T·B) память — только для малых T).
2. **Не резать матрицы циклом `setat`** — градиент не течёт в исходную матрицу
   (урок Pp-квирка, фаза 83: строки эмбеддингов никогда не обучались).
   Для обучаемого среза — `rowslice(a,r0,n)` (лента op=15, backward раздаёт
   градиент в строки r0..r0+n-1).
3. **`dtanhm` не в списке tape-операций** — на градиенты через него не
   рассчитывай; производные считай явно или через `gradm`.
4. **`matcap()` — preflight, не разрешение**: матрица ≤ 2^29 элементов;
   полная T×T при большом T не выделяется — только tiled `attn`/KV-кэш,
   для обучения — `attn_tiled` (op=16, маска T×B вместо T×T).
5. **Крайности чисел**: `log(x≤0) → -1e9`; `pow(a≤0) → 0`; деление на ноль —
   не ошибка. Проверяй входные домены сам.
6. **Лента ≤ 65536 узлов на проход** — длинные развёртки дробить на proходы
   (`tape_start` перед каждым).
7. **Формы в `backward`**: out и dout совпадать; crossentropy → 1×1, значит
   `backward(loss, ones(1,1))`.
8. **Область функции изолирована** — глобалы не видны; всё через аргументы.
9. **Индекс строк = кодовая точка**, не байт; графемные кластеры не
   объединяются (эмодзи с модификаторами — отдельные точки).
10. **`json_get` не парсер**: только `"key": "строка"`; числа/массивы/
    отсутствие ключа → `""`.
11. **`assert` — не builtin**: хелпер `assert/assert_near/assert_str`
    объявляется в начале каждого `examples/*.nr`; провал намеренно бьёт
    выход за границы → код 1 (`make test` на этом стоит).
12. **`exec` идёт через sh** — кавычки и подстановки в cmd на тебе.
13. **Параллельный matmul побитово равен N=1** — детерминизм сохраняется;
    `NEIRO_NCPU` влияет только на время. Для эталонных прогонов — SMT
    (`taskset -c 1`, `NEIRO_NCPU=1`).
14. **`freem(m)`** возвращает блок в пул (до 4096 блоков) — для длинных
    циклов с промежуточными матрицами; `gc()` чистит недостижимое, но ленту
    и градиенты бережёт.

## 9. Куда смотреть детали

- Полная спецификация: `doc/spec.md` (§3–7 builtin'ы и контракты, §9 примеры,
  §10 hint/emanations/upgrade/archive/self, §11 роадмап версий).
- Канон-примеры: `examples/xor.nr` (autograd-обучение), `examples/train.nr`
  (ручные градиенты, METRIC-контракт), `examples/transformer.nr`,
  `examples/net.nr`, `examples/classify.nr`, `examples/gc.nr`, `examples/json.nr`,
  `examples/http_srv.nr`, `examples/weights.nr`, `examples/state.nr`.
- Контракт backward: `models/neiromantik/gradcheck.nr` (relu/tanh).
- Канон-трейнер: `tools/train_v4_chainfix_rs.nr` (rowslice-линия);
  генерация с KV-кэшем: `models/neiromantik/generate.nr`.
- Регрессии промоушена: 118/38/214/214/300 (`make test`, `tools/unified_gate.sh`).
- История языка и мотивы изменений: `start.md` (фазы), `doc/algorithm-evolution-v07.md`,
  `doc/pp_frozen_quirk_20261210.md` (урок rowslice).