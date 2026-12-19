; =====================================================================
;  neiro 0.6.0 "weights, progress, live UI" — интерпретатор языка neiro
;  Чистый x86-64 NASM для Linux, без libc.
;
;  Соглашения (соблюдаются ВСЕМИ функциями ниже):
;   - сохраняются: rbx, r12-r15, rbp, rsp;
;   - свободны (могут портиться): rax, rcx, rdx, rsi, rdi, r8-r11, xmm0-7;
;   - die_* не возвращаются (печатают ошибку и завершают процесс).
;
;  Части: p1 — заголовок/данные; p2 — старт и операторный цикл;
;         p3 — лексер и парсер выражений; p4 — встроенные функции;
;         p5 — вывод, форматирование, математика, ошибки.
; =====================================================================

default rel
bits 64

%define SYS_READ   0
%define SYS_WRITE  1
%define SYS_OPEN   2
%define SYS_CLOSE  3
%define SYS_FSTAT  5
%define SYS_MMAP   9
%define SYS_MUNMAP 11
%define SYS_FORK   57
%define SYS_EXECVE 59
%define SYS_WAIT4  61
%define SYS_CLONE  56
%define SYS_SETSOCKOPT 54
%define CHILD_STACK 131072
%define MAXCPU 64
%define SYS_EXIT   60
%define SYS_CLOCK  228
%define SYS_GETPID 39
%define SYS_GETAFFINITY 204
%define SYS_UNLINK 87
%define SYS_SOCKET 41
%define SYS_CONNECT 42
%define SYS_ACCEPT 43
%define SYS_BIND 49
%define SYS_LISTEN 50
%define SYS_PIPE 22

; --- типы токенов ---
%define T_NUM 1
%define T_ID  2
%define T_STR 3
%define T_OP  4

; --- типы значений ---
%define TAG_NUM 0
%define TAG_MAT 1
%define TAG_STR 2

; --- коды операций-токенов ---
%define OP_PLUS   1
%define OP_MINUS  2
%define OP_STAR   3
%define OP_SLASH  4
%define OP_MOD    5
%define OP_ASSIGN 6
%define OP_EQ     7
%define OP_NE     8
%define OP_LT     9
%define OP_LE     10
%define OP_GT     11
%define OP_GE     12
%define OP_LP     13
%define OP_RP     14
%define OP_COMMA  15

; --- блоки if/while ---
%define BLK_IF    1
%define BLK_WHILE 2

; --- лимиты ---
%define MAXTOK   128      ; токенов на строку
%define MAXVAR   512      ; переменных
%define MAXOSTK  256      ; значений в стеке выражений
%define MAXBLK   256      ; вложенных блоков
%define MAXLINE  4096     ; строк в программе
%define FILEBUFSZ 1048576 ; размер буфера исходника (1 МБ)
%define MAXMATELEM 0x100000000 ; ≤ 2^32 элементов в матрице (T=61440: 3.78e9 < 4.29e9; плотная матрица всё равно упирается в RAM/VRAM — matcap() лишь preflight)
%define ATTN_TILE 512         ; строкей тайла attend: O(ATTN_TILE*T) памяти вместо O(T^2)
%define MAXFN    128
%define MLIVE_MAX 8192       ; пользовательских функций
%define MHASH_SIZE 16384     ; v0.7.0.1: х mark_root, степень 2, > 2*MLIVE_MAX
; --- v0.4 G2: лента autograd и таблица градиентов ---
%define TAPE_MAX 65536       ; узлов ленты на один прямой проход
%define TAPE_NODE 40         ; {op, in1, in2, out, aux} по 8 байт
%define GTAB_MAX 65536       ; записей {ptr, grad}
%define MAXFNARG 8        ; параметров у функции
%define MAXDEPTH 256       ; глубина рекурсии (лимит стека значений ~250)
%define STRARENA 4194304  ; размер чанка арены строковых значений (4 МБ, растёт)

; ---------------------------------------------------------------------
;  .rodata: строки и числовые константы
; ---------------------------------------------------------------------
section .rodata
resolvpath: db "/etc/resolv.conf", 0
dns_word:  db "nameserver"

s_banner:  db "neiro 0.7.0.8 «autograd» (x86-64 linux, без libc)",10
s_banner_len equ $-s_banner
s_version: db "0.7.0.8"
s_version_len equ $-s_version
lang_ru:   db "ru"
lang_ru_len equ $-lang_ru
lang_en:   db "en"
lang_en_len equ $-lang_en
env_lang_name:  db "NEIRO_LANG"
env_lang_name_len equ $-env_lang_name
env_lang2_name: db "LANG"
env_lang2_name_len equ $-env_lang2_name

s_usage:   db "использование: ni файл.nr | ni version | ni hint «задача» | ni bench",10
           db "               ni upgrade [задача] | ni archive | ni emanations «задача»",10
           db "               ni self [файл.nr]   # компилятор neiro->asm + self-hosting",10
           db "               ni ui [ru|en] [watch]  # процессы языка и прогресс",10
s_usage_len equ $-s_usage

s_upg:     db "upgrade: снапшот + изолированная сборка/тесты + откат;",10
           db "  с задачей — патч локальной LLM (Ollama, localhost:11434)",10
           db " 2) патч исходников neiro + обновление doc/spec.md;",10
           db " 3) пересборка make и прогон примеров; провал = откат.",10
           db " Полное описание: doc/spec.md §10.2",10
s_upg_len equ $-s_upg

; --- сообщения ошибок ---
e_open:    db "не удалось открыть файл"
e_open_len equ $-e_open
e_read:    db "не удалось прочитать файл"
e_read_len equ $-e_read
e_manyline: db "слишком много строк в программе"
e_manyline_len equ $-e_manyline
e_manytok: db "слишком много токенов в строке"
e_manytok_len equ $-e_manytok
e_badchar: db "недопустимый символ"
e_badchar_len equ $-e_badchar
e_unterm:  db "незакрытая кавычка строки"
e_unterm_len equ $-e_unterm
e_unkvar:  db "неизвестное имя"
e_unkvar_len equ $-e_unkvar
e_unkfn:   db "неизвестная функция"
e_unkfn_len equ $-e_unkfn
e_unkstmt: db "неизвестный оператор"
e_unkstmt_len equ $-e_unkstmt
e_wantnum: db "ожидалось число"
e_wantnum_len equ $-e_wantnum
e_wantmat: db "ожидалась матрица"
e_wantmat_len equ $-e_wantmat
e_dimmm:   db "размеры несовместимы для matmul"
e_dimmm_len equ $-e_dimmm
e_dimew:   db "размеры матриц не совпадают"
e_dimew_len equ $-e_dimew
e_oob:     db "индекс вне границ матрицы"
e_oob_len equ $-e_oob
e_args:    db "неверное число аргументов"
e_args_len equ $-e_args
e_bigmat:  db "слишком большая матрица"
e_bigmat_len equ $-e_bigmat
e_axis:    db "ось должна быть 0 (столбцы) или 1 (строки)"
e_axis_len equ $-e_axis
e_expr:    db "ожидалось выражение"
e_expr_len equ $-e_expr
e_rparen:  db "ожидалась ')'"
e_rparen_len equ $-e_rparen
e_commarp: db "ожидалась ',' или ')'"
e_commarp_len equ $-e_commarp
e_ostk:    db "переполнение стека значений"
e_ostk_len equ $-e_ostk
e_bstk:    db "переполнение стека блоков"
e_bstk_len equ $-e_bstk
e_nolend:  db "не найден закрывающийся end"
e_nolend_len equ $-e_nolend
e_aloneend: db "end без открытого блока"
e_aloneend_len equ $-e_aloneend
e_aloneelse: db "else без if"
e_aloneelse_len equ $-e_aloneelse
e_strexpr: db "строка допустима только в print"
e_strexpr_len equ $-e_strexpr
e_assign:  db "после имени в let ожидалось '='"
e_assign_len equ $-e_assign
e_letname: db "после let ожидалось имя"
e_letname_len equ $-e_letname
e_stmt1:   db "строка должна начинаться оператором (let/print/if/else/while/end)"
e_stmt1_len equ $-e_stmt1
e_mmap:    db "mmap не выделил память"
e_mmap_len equ $-e_mmap
e_matvals: db "слишком много значений в mat(...)"
e_matvals_len equ $-e_matvals
e_retout:  db "return вне функции"
e_retout_len equ $-e_retout
e_brkout:  db "break вне цикла"
e_brkout_len equ $-e_brkout
e_badfn:   db "неверное объявление func"
e_badfn_len equ $-e_badfn
e_deep:    db "слишком глубокая рекурсия"
e_deep_len equ $-e_deep
e_badpath: db "не удалось открыть файл весов"
e_badpath_len equ $-e_badpath
e_badfmt:  db "неверный формат файла весов"
e_badfmt_len equ $-e_badfmt
e_toomanyfn: db "слишком много функций"
e_toomanyfn_len equ $-e_toomanyfn
e_strfull: db "переполнена арена строк"
e_strfull_len equ $-e_strfull
e_execfail: db "не удалось выполнить команду"
e_execfail_len equ $-e_execfail
e_needstr: db "ожидалась строка"
e_needstr_len equ $-e_needstr
e_nazmark: db "нет маркера формата NAZ (_NAZ1_)"
e_nazmark_len equ $-e_nazmark
e_tapefull: db "переполнение ленты autograd (tape_start)"
e_tapefull_len equ $-e_tapefull

; --- константы с плавающей точкой ---
align 8
c_0:    dq 0.0
c_h:    dq 0.5
c_1:    dq 1.0
c_m1:   dq -1.0
c_2:    dq 2.0
c_20:   dq 20.0
c_m20:  dq -20.0
c_10:   dq 10.0
c_1e9:  dq 1000000000.0
c_ln2:  dq 0.6931471805599453
c_log2e: dq 1.4426950408889634
c_2p53inv: dq 1.1102230246251565e-16   ; 1/2^53
c_1e5:  dq 1.0e-5
c_2e5:  dq 2.0e-5
c_epsmce: dq 1.0e-30          ; знаменатель в ag_mce_dp: p=0 давал Inf и взрыв весов
pc1:    dq 0.5          ; коэффициенты полинома e^u (Хорнер, старший вниз)
pc2:    dq 0.16666666666666666
pc3:    dq 0.041666666666666664
pc4:    dq 0.008333333333333333
pc5:    dq 0.001388888888888889
pc6:    dq 0.0001984126984126984
pc7:    dq 2.48015873015873e-5

; --- v0.4 G3: ln(x) = e*ln2 + 2*(u + u^3/3 + ...), u=(m-1)/(m+1) ---
lc3:    dq 0.3333333333333333
lc5:    dq 0.2
lc7:    dq 0.14285714285714285
lc9:    dq 0.1111111111111111
lc11:   dq 0.09090909090909091
lc13:   dq 0.07692307692307693
lc15:   dq 0.06666666666666667
lc17:   dq 0.058823529411764705
lc19:   dq 0.05263157894736842
lc21:   dq 0.047619047619047616
c_mbig: dq -1000000000.0     ; ln(0) и прочие неположительные -> большой штраф

; --- имена встроенных функций (для диспетчеризации) ---
bn_rand:      db "rand"
bn_rand_len   equ $-bn_rand
bn_time:      db "time"
bn_time_len   equ $-bn_time
bn_random:    db "random"
bn_random_len equ $-bn_random
bn_zeros:     db "zeros"
bn_zeros_len  equ $-bn_zeros
bn_ones:      db "ones"
bn_ones_len   equ $-bn_ones
bn_mat:       db "mat"
bn_mat_len    equ $-bn_mat
bn_matmul:    db "matmul"
bn_matmul_len equ $-bn_matmul
bn_addm:      db "addm"
bn_addm_len   equ $-bn_addm
bn_subm:      db "subm"
bn_subm_len   equ $-bn_subm
bn_mulm:      db "mulm"
bn_mulm_len   equ $-bn_mulm
bn_scalem:    db "scalem"
bn_scalem_len equ $-bn_scalem
bn_tanhm:     db "tanhm"
bn_tanhm_len  equ $-bn_tanhm
bn_dtanhm:    db "dtanhm"
bn_dtanhm_len equ $-bn_dtanhm
bn_tanh:      db "tanh"
bn_tanh_len   equ $-bn_tanh
bn_exp:       db "exp"
bn_exp_len    equ $-bn_exp
bn_abs:       db "abs"
bn_abs_len    equ $-bn_abs
bn_sqrt:      db "sqrt"
bn_sqrt_len   equ $-bn_sqrt
bn_log:       db "log"
bn_log_len    equ $-bn_log
bn_log_ru:    db "лог"
bn_log_ru_len equ $-bn_log_ru
bn_floor:     db "floor"
bn_floor_len  equ $-bn_floor
bn_ceil:      db "ceil"
bn_ceil_len   equ $-bn_ceil
bn_min:       db "min"
bn_min_len    equ $-bn_min
bn_max:       db "max"
bn_max_len    equ $-bn_max
bn_gcd:       db "gcd"
bn_gcd_len    equ $-bn_gcd
bn_relu:      db "relu"
bn_relu_len   equ $-bn_relu
bn_sigmoid:   db "sigmoid"
bn_sigmoid_len equ $-bn_sigmoid
bn_argmax:    db "argmax"
bn_argmax_len equ $-bn_argmax
bn_argmax_ru: db "аргмакс"
bn_argmax_ru_len equ $-bn_argmax_ru
bn_argmaxrow: db "argmaxrow"
bn_argmaxrow_len equ $-bn_argmaxrow
bn_codepoints: db "codepoints"
bn_codepoints_len equ $-bn_codepoints
bn_transpose: db "transpose"
bn_transpose_len equ $-bn_transpose
bn_rowslice: db "rowslice"
bn_rowslice_len equ $-bn_rowslice
bn_mean:      db "mean"
bn_mean_len   equ $-bn_mean
bn_rows:      db "rows"
bn_rows_len   equ $-bn_rows
bn_cols:      db "cols"
bn_cols_len   equ $-bn_cols
bn_at:        db "at"
bn_at_len     equ $-bn_at
bn_setat:     db "setat"
bn_setat_len  equ $-bn_setat
bn_colsum:    db "colsum"
bn_colsum_len equ $-bn_colsum
bn_rowsum:    db "rowsum"
bn_rowsum_len equ $-bn_rowsum
; --- v0.4 G3: операции для реальных сетей ---
bn_sum:       db "sum"
bn_sum_len    equ $-bn_sum
bn_sum_ru:    db "сумма"
bn_sum_ru_len equ $-bn_sum_ru
bn_softmax:   db "softmax"
bn_softmax_len equ $-bn_softmax
; --- v0.7 long-context: публичные builtin'ы ---
bn_attn:      db "attn"
bn_attn_len   equ $-bn_attn
bn_attn_tiled: db "attn_tiled"
bn_attn_tiled_len equ $-bn_attn_tiled
; --- v0.7.0.8: attn_causal_tiled (op=17) — causal-native, без mask ---
bn_attn_causal_tiled: db "attn_causal_tiled"
bn_attn_causal_tiled_len equ $-bn_attn_causal_tiled
bn_matcap:    db "matcap"
bn_matcap_len equ $-bn_matcap
bn_gpumatmul: db "gpumatmul"
bn_gpumatmul_len equ $-bn_gpumatmul
bn_softmax_ru: db "софтмакс"
bn_softmax_ru_len equ $-bn_softmax_ru
bn_crossentropy: db "crossentropy"
bn_crossentropy_len equ $-bn_crossentropy
bn_crossentropy_ru: db "кроссэнтропия"
bn_crossentropy_ru_len equ $-bn_crossentropy_ru
; --- v0.8: маскированная кроссэнтропия (паддинг не даёт градиента) ---
bn_mce:       db "masked_crossentropy"
bn_mce_len    equ $-bn_mce
bn_save:      db "save"
bn_save_len   equ $-bn_save
bn_load:      db "load"
bn_load_len   equ $-bn_load
bn_exec:      db "exec"
bn_exec_len   equ $-bn_exec
bn_seed:      db "seed"
bn_seed_len   equ $-bn_seed
bn_readfile:  db "readfile"
bn_readfile_len equ $-bn_readfile
bn_fopen:     db "fopen"
bn_fopen_len  equ $-bn_fopen
bn_fputs:     db "fputs"
bn_fputs_len  equ $-bn_fputs
bn_fputc:     db "fputc"
bn_fputc_len  equ $-bn_fputc
bn_fputi:     db "fputi"
bn_fputi_len  equ $-bn_fputi
bn_fputf:     db "fputf"
bn_fputf_len  equ $-bn_fputf
bn_fclose:    db "fclose"
bn_fclose_len equ $-bn_fclose
bn_argc:      db "argc"
bn_argc_len   equ $-bn_argc
bn_env:       db "env"
bn_env_len    equ $-bn_env
bn_exit:      db "exit"
bn_exit_len   equ $-bn_exit
bn_pow:       db "pow"
bn_pow_len    equ $-bn_pow
bn_round:     db "round"
bn_round_len  equ $-bn_round
bn_arg:       db "arg"
bn_arg_len    equ $-bn_arg
bn_slen:      db "slen"
bn_slen_len   equ $-bn_slen
bn_schr:      db "schr"
bn_schr_len   equ $-bn_schr
bn_blen:      db "blen"
bn_blen_len   equ $-bn_blen
bn_bchr:      db "bchr"
bn_bchr_len   equ $-bn_bchr
bn_strcat:    db "strcat"
bn_strcat_len equ $-bn_strcat
bn_substr:    db "substr"
bn_substr_len equ $-bn_substr
bn_strfind:   db "strfind"
bn_strfind_len equ $-bn_strfind
bn_strcmp:    db "strcmp"
bn_strcmp_len equ $-bn_strcmp
bn_streq:     db "streq"
bn_streq_len  equ $-bn_streq
bn_tostr:     db "tostr"
bn_tostr_len  equ $-bn_tostr
bn_itos:      db "itos"
bn_itos_len   equ $-bn_itos
bn_chr:       db "chr"
bn_chr_len    equ $-bn_chr
bn_tostr_ru:  db "в_строку"
bn_tostr_ru_len equ $-bn_tostr_ru
bn_itos_ru:   db "в_целое"
bn_itos_ru_len equ $-bn_itos_ru
bn_chr_ru:    db "символ"
bn_chr_ru_len equ $-bn_chr_ru
bn_read_text: db "read_text"
bn_read_text_len equ $-bn_read_text
bn_write_text: db "write_text"
bn_write_text_len equ $-bn_write_text
bn_append_text: db "append_text"
bn_append_text_len equ $-bn_append_text
bn_tonum:     db "tonum"
bn_tonum_len  equ $-bn_tonum
bn_version:   db "version"
bn_version_len equ $-bn_version
bn_lang:      db "lang"
bn_lang_len   equ $-bn_lang
bn_read_text_ru: db "читать_текст"
bn_read_text_ru_len equ $-bn_read_text_ru
bn_write_text_ru: db "записать_текст"
bn_write_text_ru_len equ $-bn_write_text_ru
bn_append_text_ru: db "дописать_текст"
bn_append_text_ru_len equ $-bn_append_text_ru
bn_tonum_ru:  db "в_число"
bn_tonum_ru_len equ $-bn_tonum_ru
bn_version_ru: db "версия"
bn_version_ru_len equ $-bn_version_ru
bn_lang_ru:   db "язык"
bn_lang_ru_len equ $-bn_lang_ru
bn_grad:      db "grad"
bn_grad_len   equ $-bn_grad
bn_gradm:     db "gradm"
bn_gradm_len  equ $-bn_gradm
bn_grad_ru:   db "градиент"
bn_grad_ru_len equ $-bn_grad_ru
bn_gradm_ru:  db "градиент_м"
bn_gradm_ru_len equ $-bn_gradm_ru
; --- v0.4 G2: reverse-mode autograd ---
bn_tape_start: db "tape_start"
bn_tape_start_len equ $-bn_tape_start
bn_tape_stop:  db "tape_stop"
bn_tape_stop_len equ $-bn_tape_stop
bn_backward:   db "backward"
bn_backward_len equ $-bn_backward
bn_grad_of:    db "grad_of"
bn_grad_of_len equ $-bn_grad_of
bn_tape_start_ru: db "запись_начать"
bn_tape_start_ru_len equ $-bn_tape_start_ru
bn_backward_ru:   db "обратный_ход"
bn_backward_ru_len equ $-bn_backward_ru
bn_grad_of_ru:    db "градиент_по"
bn_grad_of_ru_len equ $-bn_grad_of_ru
bn_tape_len:      db "tape_len"
bn_tape_len_len   equ $-bn_tape_len
bn_tape_len_ru:   db "длина_ленты"
bn_tape_len_ru_len equ $-bn_tape_len_ru
bn_gc:        db "gc"
bn_gc_len     equ $-bn_gc
bn_gc_ru:     db "собрать_мусор"
bn_gc_ru_len  equ $-bn_gc_ru
; --- v0.5 R0: ресурсы машины ---
bn_ncpu:      db "ncpu"
bn_ncpu_len   equ $-bn_ncpu
bn_ncpu_ru:   db "ядер"
bn_ncpu_ru_len equ $-bn_ncpu_ru
bn_cpuinfo:   db "cpuinfo"
bn_cpuinfo_len equ $-bn_cpuinfo
bn_cpuinfo_ru: db "процессор"
bn_cpuinfo_ru_len equ $-bn_cpuinfo_ru
bn_dns_a:     db "dns_a"
bn_dns_a_len  equ $-bn_dns_a
bn_strcat_ru: db "склеить"
bn_strcat_ru_len equ $-bn_strcat_ru
bn_substr_ru: db "подстрока"
bn_substr_ru_len equ $-bn_substr_ru
bn_strfind_ru: db "найти_строку"
bn_strfind_ru_len equ $-bn_strfind_ru
bn_strcmp_ru: db "сравнить_строки"
bn_strcmp_ru_len equ $-bn_strcmp_ru
bn_streq_ru:  db "строки_равны"
bn_streq_ru_len equ $-bn_streq_ru

; --- v0.3: исполнение NAZ, состояние, память, сеть ---
bn_naz_run:     db "naz_run"
bn_naz_run_len  equ $-bn_naz_run
bn_naz_exec:    db "naz_exec"
bn_naz_exec_len equ $-bn_naz_exec
bn_naz_run_ru:  db "нейро_выполнить"
bn_naz_run_ru_len equ $-bn_naz_run_ru
bn_naz_exec_ru: db "нейро_команда"
bn_naz_exec_ru_len equ $-bn_naz_exec_ru

bn_freem:     db "freem"
bn_freem_len  equ $-bn_freem
bn_freem_ru:  db "освободить"
bn_freem_ru_len equ $-bn_freem_ru

bn_dump:      db "dump"
bn_dump_len   equ $-bn_dump
bn_restore:   db "restore"
bn_restore_len equ $-bn_restore
bn_dump_ru:   db "снимок"
bn_dump_ru_len equ $-bn_dump_ru
bn_restore_ru: db "восстановить"
bn_restore_ru_len equ $-bn_restore_ru

bn_tcp_connect: db "tcp_connect"
bn_tcp_connect_len equ $-bn_tcp_connect
bn_tcp_send:    db "tcp_send"
bn_tcp_send_len equ $-bn_tcp_send
bn_tcp_recv:    db "tcp_recv"
bn_tcp_recv_len equ $-bn_tcp_recv
bn_tcp_close:   db "tcp_close"
bn_tcp_close_len equ $-bn_tcp_close
bn_tcp_listen:  db "tcp_listen"
bn_tcp_listen_len equ $-bn_tcp_listen
bn_tcp_accept:  db "tcp_accept"
bn_tcp_accept_len equ $-bn_tcp_accept
bn_json_escape: db "json_escape"
bn_json_escape_len equ $-bn_json_escape
bn_json_get:    db "json_get"
bn_json_get_len equ $-bn_json_get
json_hex:       db "0123456789abcdef"
bn_http_post:   db "http_post"
bn_http_post_len equ $-bn_http_post

; --- NEIRO-азбука (NAZ): русский + английский алфавиты в неиро-форме ---
bn_nazbuka:    db "nazbuka"
bn_nazbuka_len equ $-bn_nazbuka
bn_neiro:      db "neiro"
bn_neiro_len   equ $-bn_neiro
bn_unneiro:    db "unneiro"
bn_unneiro_len equ $-bn_unneiro
; кириллические псевдонимы тех же функций
bn_azbuka:     db "азбука"
bn_azbuka_len  equ $-bn_azbuka
bn_neiro_ru:   db "нейро"
bn_neiro_ru_len equ $-bn_neiro_ru
bn_unneiro_ru: db "разнейро"
bn_unneiro_ru_len equ $-bn_unneiro_ru
; сами алфавиты как строки языка
bn_abc_ru:     db "alphabet_ru"
bn_abc_ru_len  equ $-bn_abc_ru
bn_abc_en:     db "alphabet_en"
bn_abc_en_len  equ $-bn_abc_en
bn_abc_ru_ru:  db "алфавит_рус"
bn_abc_ru_ru_len equ $-bn_abc_ru_ru
bn_abc_en_ru:  db "алфавит_англ"
bn_abc_en_ru_len equ $-bn_abc_en_ru

; --- имена операторов языка (для сравнения первых слов строки) ---
kw_let:   db "let"
kw_let_len equ $-kw_let
kw_print: db "print"
kw_print_len equ $-kw_print
kw_if:    db "if"
kw_if_len equ $-kw_if
kw_else:  db "else"
kw_else_len equ $-kw_else
kw_while: db "while"
kw_while_len equ $-kw_while
kw_end:   db "end"
kw_end_len equ $-kw_end
kw_func:  db "func"
kw_func_len equ $-kw_func
kw_return: db "return"
kw_return_len equ $-kw_return
kw_break: db "break"
kw_break_len equ $-kw_break

; --- русские псевдонимы операторов (алфавит языка) ---
kw_let_ru:    db "пусть"
kw_let_ru_len equ $-kw_let_ru
kw_print_ru:  db "печать"
kw_print_ru_len equ $-kw_print_ru
kw_if_ru:     db "если"
kw_if_ru_len  equ $-kw_if_ru
kw_else_ru:   db "иначе"
kw_else_ru_len equ $-kw_else_ru
kw_while_ru:  db "пока"
kw_while_ru_len equ $-kw_while_ru
kw_end_ru:    db "конец"
kw_end_ru_len equ $-kw_end_ru
kw_func_ru:   db "функция"
kw_func_ru_len equ $-kw_func_ru
kw_return_ru: db "вернуть"
kw_return_ru_len equ $-kw_return_ru
kw_break_ru:  db "стоп"
kw_break_ru_len equ $-kw_break_ru

; --- аргументы CLI ---
cli_version: db "version"
cli_version_len equ $-cli_version
cli_upgrade:  db "upgrade"
cli_upgrade_len equ $-cli_upgrade
cli_hint:     db "hint"
cli_hint_len equ $-cli_hint
cli_bench:    db "bench"
cli_bench_len equ $-cli_bench
cli_archive:  db "archive"
cli_archive_len equ $-cli_archive
cli_eman:     db "emanations"
cli_eman_len equ $-cli_eman
cli_self:     db "self"
cli_self_len equ $-cli_self
cli_ui:       db "ui"
cli_ui_len equ $-cli_ui

; --- внешние инструменты (T2/T3/T4) ---
tool_upgrade: db "tools/upgrade.sh",0
tool_archive: db "tools/archive.sh",0
tool_eman:    db "tools/emanations.sh",0
tool_self:    db "tools/self.sh",0

; --- v0.3: NAZ-исполнение ---
proc_self:  db "/proc/self/exe",0
ui_rel:     db "examples/ui.nr",0
ui_missing: db "ui: не найден examples/ui.nr — запускайте из корня репозитория",10
ui_missing_len equ $-ui_missing
naz_prefix: db "/tmp/neiro_naz_"
naz_prefix_len equ $-naz_prefix
naz_suffix: db ".nr",0
s_nazexec:  db "не удалось выполнить NAZ-программу",10
s_nazexec_len equ $-s_nazexec

; --- v0.3: состояние (NRS1) ---
nrs_magic: db "NRS1"

; --- v0.3: сеть / HTTP ---
net_localhost: db "localhost"
net_localhost_len equ $-net_localhost
http_post_hdr:    db "POST "
http_post_hdr_len equ $-http_post_hdr
http_host_hdr:    db " HTTP/1.1",13,10,"Host: "
http_host_hdr_len equ $-http_host_hdr
http_ctype_hdr:   db 13,10,"Content-Type: application/json",13,10,"Content-Length: "
http_ctype_hdr_len equ $-http_ctype_hdr
http_end_hdr:     db 13,10,"Connection: close",13,10,13,10
http_end_hdr_len equ $-http_end_hdr

; --- подсказки (hint): ключевые слова и тексты ---
hk_xor:  db "xor"
hk_xor_len equ $-hk_xor
ht_xor: db "Обучение маленькой сети на XOR (каркас):",10
        db "  let X = mat(4, 2,  0,0,  0,1,  1,0,  1,1)",10
        db "  let Y = mat(4, 1,  0, 1, 1, 0)",10
        db "  let W1 = random(2, 2, 1.0)   # веса, [-1,1]",10
        db "  let W2 = random(2, 1, 1.0)",10
        db "  while epoch < 5000",10
        db "      let Z1 = addm(matmul(X, W1), matmul(ones(4,1), B1))",10
        db "      ... см. examples/xor.nr",10
ht_xor_len equ $-ht_xor

hk_train: db "обуч"
hk_train_len equ $-hk_train
ht_train: db "Каркас обучения (градиентный спуск):",10
        db "  while epoch < 100",10
        db "      # прямой проход",10
        db "      let O = tanhm(addm(matmul(X, W), B))",10
        db "      # ошибка и градиент",10
        db "      let E = subm(O, Y)",10
        db "      # шаг: W = W - eta * dW",10
        db "      let W = subm(W, scalem(dW, eta / n))",10
        db "  end",10
ht_train_len equ $-ht_train

hk_mat:  db "матриц"
hk_mat_len equ $-hk_mat
ht_mat: db "Матрицы: создание и линейная алгебра:",10
        db "  zeros(r,c) ones(r,c) random(r,c,k) mat(r,c, значения...)",10
        db "  matmul(a,b) transpose(a) addm subm mulm scalem",10
        db "  rowslice(m,r0,n) — срез строк [r0,r0+n), градиент проходит (0.7.0.6)",10
        db "  поэлементные активации: tanhm(a) dtanhm(a)",10
        db "  доступ: at(m,i,j) setat(m,i,j,v), размеры: rows(m) cols(m)",10
        db "  индексация с нуля, хранение по строкам (row-major)",10
ht_mat_len equ $-ht_mat

hk_mat2: db "matmul"
hk_mat2_len equ $-hk_mat2

hk_rnd:  db "случа"
hk_rnd_len equ $-hk_rnd
ht_rnd: db "Случайность и инициализация весов:",10
        db "  rand()        # [0,1)",10
        db "  rand(10)      # [0,10)",10
        db "  random(r,c,k) # матрица r на c из [-k,k]",10
ht_rnd_len equ $-ht_rnd

hint_none: db "Подсказка не найдена. Попробуй ключевые слова:",10
            db "  xor, обуч, матриц, matmul, случа",10
            db "Полная документация: doc/spec.md",10
hint_none_len equ $-hint_none

hint_need: db "использование: ni hint «задача словами»",10
hint_need_len equ $-hint_need

; --- bench ---
bench_sizes: dq 64, 96, 128, 192, 256, 512
bench_nsizes equ 6
BENCH_WARMUP equ 2
BENCH_REPS equ 5
b_lbl:    db "matmul "
b_lbl_len equ $-b_lbl
b_x:      db "x"
b_x_len   equ $-b_x
b_colon:  db ": "
b_colon_len equ $-b_colon
b_sec:    db " s, "
b_sec_len equ $-b_sec
b_gflops: db " GFLOPS",10
b_gflops_len equ $-b_gflops
b_m_lbl:  db "M="
b_m_lbl_len equ $-b_m_lbl
b_n_lbl:  db " N="
b_n_lbl_len equ $-b_n_lbl
b_nused_lbl: db " N_used="
b_nused_lbl_len equ $-b_nused_lbl
b_gfl:    db " gflops="
b_gfl_len equ $-b_gfl
b_eff:    db " eff="
b_eff_len equ $-b_eff
b_range_l: db " ["
b_range_l_len equ $-b_range_l
b_range_d: db ".."
b_range_d_len equ $-b_range_d
b_range_r: db "]"
b_range_r_len equ $-b_range_r
b_pool:   db " pool="
b_pool_len equ $-b_pool
b_slash:  db "/"
b_slash_len equ $-b_slash
b_pool_h: db "pool: hits="
b_pool_h_len equ $-b_pool_h
b_pool_m: db ", misses="
b_pool_m_len equ $-b_pool_m
b_nl: db 10
b_nl_len equ $-b_nl

; --- v0.5 R0: ресурсы машины ---
cgv2_path: db "/sys/fs/cgroup/cpu.max", 0
cgv1_quota_path: db "/sys/fs/cgroup/cpu/cpu.cfs_quota_us", 0
cgv1_period_path: db "/sys/fs/cgroup/cpu/cpu.cfs_period_us", 0
proc_self_cgroup_path: db "/proc/self/cgroup", 0
cgroup_mount: db "/sys/fs/cgroup", 0
cgv2_suffix: db "/cpu.max", 0
env_ncpu_name: db "NEIRO_NCPU="
env_ncpu_name_len equ $-env_ncpu_name
proc_cpuinfo_path: db "/proc/cpuinfo", 0
ci_aff:  db "affinity="
ci_aff_len equ $-ci_aff
ci_cg:   db " cgroup="
ci_cg_len equ $-ci_cg
ci_eff:  db " effective="
ci_eff_len equ $-ci_eff
ci_avx:  db " avx2="
ci_avx_len equ $-ci_avx
ci_freq: db " freq_ghz="
ci_freq_len equ $-ci_freq
ci_zero: db "0.0"
ci_zero_len equ $-ci_zero
cpuinfo_lbl: db "cpuinfo: "
cpuinfo_lbl_len equ $-cpuinfo_lbl
ncpu_lbl: db "ncpu: "
ncpu_lbl_len equ $-ncpu_lbl

; ---------------------------------------------------------------------
;  .bss: всё состояние интерпретатора
; ---------------------------------------------------------------------
section .bss
alignb 8
argc_v:  resq 1
argv0:   resq 1
argv1:   resq 1
argv2:   resq 1
envp_ptr: resq 1

filebuf: resb FILEBUFSZ
filesize: resq 1
lines:   resq MAXLINE
nlines:  resq 1

toks:    resb MAXTOK*32      ; токен: {type, ptr, len, val} по 8 байт
ntoks:   resq 1
tokpos:  resq 1

vars:    resb MAXVAR*32      ; переменная: {nameptr, namelen, tag, val}
nvars:   resq 1

ostack:  resb MAXOSTK*16     ; значение: {tag, val}
valsp:     resq 1               ; количество значений

bstack:  resb MAXBLK*16      ; блок: {kind, line}
bsp:     resq 1               ; количество открытых блоков

curline: resq 1
rndstate: resq 1
has_avx2: resb 1

cb_nameptr: resq 1
cb_namelen: resq 1
cb_argc:    resq 1
s_id_ptr:   resq 1
s_id_len:   resq 1
cur_op:     resq 1
call_argc: resq 1
cur_op2:    resq 1            ; запасная ячейка
lk_wlen:    resq 1           ; длина слова в line_keyword
rand_k:     resq 1           ; множитель k в b_rand/b_random (живёт через call urand)
map_cnt:    resq 1           ; счётчик элементов в map_m (живёт через call tanh_d)

outbuf:  resb 256
tmpdec:       resb 64
; отдельный буфер для цифр dec_put: нельзя использовать tmpdec одновременно
; как источник цифр и как выход, иначе 82 -> 88 (перезапись 2-й цифры 1-й).
dec_digits:   resb 64
mat_args: resq 256
tspec:   resq 2

; --- пользовательские функции ---
; fns[i] = {nameptr, namelen, startline, endline, nparams} по 40 байт
fns:     resb MAXFN*40
; fnp[i][p] = {ptr, len} по 16 байт
fnp:     resb MAXFN*MAXFNARG*16
nfuncs:  resq 1
line_funcend: resq MAXLINE  ; для строки-начала func -> строка end
ret_flag: resq 1
ret_tag:  resq 1
ret_val:  resq 1
call_depth: resq 1
brk_line: resq 1
brk_idx:  resq 1

; --- строковые значения (растущая арена: чанки через mmap) ---
str_arena_ptr: resq 1
str_arena_cap: resq 1
str_used:      resq 1

; --- буфер NEIRO-азбуки (кодирование/декодирование) ---
; каждый байт входа даёт максимум 2 байта NAZ, поэтому 2*STRARENA
nazbuf:    resb STRARENA*2

; --- v0.3: исполнение NAZ-программ и сеть ---
nazpath:   resb 64
exe_path:  resb 64
self_argv: resq 3
; --- v0.3: арена переиспользования матриц (GC) ---
mfree:     resq 4096
mfree_n:   resq 1
mlive:     resq MLIVE_MAX
mlive_n:   resq 1
mmarks:    resb MLIVE_MAX
mhash:     resq MHASH_SIZE      ; v0.7.0.1: ptr -> mlive-индекс+1 (0 = пусто)
stack_top: resq 1
; --- v0.3: сеть / HTTP ---
netbuf:    resb FILEBUFSZ
reqbuf:    resb FILEBUFSZ
sockaddr:  resb 16
net_optval: resd 1
bench_avx2: resb 1
dnsbuf:    resb 512
dnsconf:   resb 4096
dns_tmp:   resb 4
dns_ns:    resb 4
dns_tv:    resq 2

; --- запуск внешних команд ---
argv_box: resq 4
up_argv:  resq 4
wait_status: resq 1
iobuf:   resb FILEBUFSZ     ; буфер для load/save
statbuf: resb 144           ; struct stat (st_size по смещению 48)
io_len:  resq 1
bench_t0: resq 1
bench_el: resq 1
bench_gf: resq 1
bench_gmin: resq 1
bench_gmax: resq 1
bench_times: resq 8
bench_base: resq 8
bench_idx: resq 1
pool_hits: resq 1
pool_misses: resq 1
mm_jj:    resq 1
mp_n:      resq 1
mp_chunk:  resq 1
mp_spawned: resq 1
mp_force_n: resq 1
bench_nmax: resq 1
ncpu_cap:  resq 1
mp_pids:   resq MAXCPU-1
mp_stacks: resb CHILD_STACK*(MAXCPU-1)

; --- v0.4 G2: reverse-mode autograd ---
tape_on:   resq 1
tape_n:    resq 1
tape_nodes: resb TAPE_MAX*TAPE_NODE
gtab_n:    resq 1
gtab:      resb GTAB_MAX*16

; --- v0.4 G3: softmax / crossentropy / broadcast ---
ew_r:      resq 1
ew_c:      resq 1
sm_row:    resq 1
sm_max:    resq 1
sm_sum:    resq 1
ce_sum:    resq 1
mce_count: resq 1
ag_scalar: resq 1
ag_t0:     resq 1
ag_t1:     resq 1

; --- v0.7 long-context: tiled attention (inference-only) ---
at_q:      resq 1
at_k:      resq 1
at_v:      resq 1
at_s:      resq 1
at_o:      resq 1
at_i0:     resq 1
at_t:      resq 1
at_b:      resq 1
at_blim:   resq 1     ; v0.7.0.4: необязательный 4-й аргумент attn(q,k,v,n)
at_d:      resq 1
at_dv:     resq 1
at_scale:  resq 1
at_max:    resq 1
at_sum:    resq 1
at_row:    resq 1
at_i:      resq 1
at_j:      resq 1
at_qrow:   resq 1
at_krow:   resq 1
at_vrow:   resq 1
at_srow:   resq 1
at_orow:   resq 1

; --- v0.7.0.7: attn_tiled tape-узел (op=16): входы по позиции ленты ---
atn_q:      resq TAPE_MAX
atn_k:      resq TAPE_MAX
atn_v:      resq TAPE_MAX
atn_mask:   resq TAPE_MAX
atn_sc:     resq TAPE_MAX
at_fwd_sc:  resq 1
at_fwd_mask: resq 1
at_mrow:    resq 1
od_pos:     resq 1
od_q:       resq 1
od_k:       resq 1
od_v:       resq 1
od_mask:    resq 1
od_sc:      resq 1
od_T:       resq 1
od_B:       resq 1
od_n:       resq 1
od_S:       resq 1
od_Sm:      resq 1
od_A:       resq 1
od_dA:      resq 1
od_dS:      resq 1
od_rs:      resq 1
; --- v0.7.0.8: op=17 attn_causal_tiled backward scratch ---
act_pos:    resq 1
act_q:      resq 1
act_k:      resq 1
act_v:      resq 1
act_T:      resq 1
act_B:      resq 1
act_D:      resq 1
act_DV:     resq 1
act_i0:     resq 1
act_tr:     resq 1
act_KT:     resq 1
act_VT:     resq 1
act_dQ:     resq 1
act_dK:     resq 1
act_dV:     resq 1
act_Qt:     resq 1
act_Ot:     resq 1
act_St:     resq 1
act_At:     resq 1
act_dA:     resq 1
act_dSt:    resq 1
act_dKt:    resq 1
act_dVt:    resq 1
act_dQt:    resq 1
act_T1:     resq 1
act_rs:     resq 1
act_n:      resq 1

; --- v0.5 R0: ресурсы машины ---
cpu_valid: resq 1
cpu_aff:   resq 1
cpu_quota: resq 1
cpu_eff:   resq 1
cpu_freq_tenths: resq 1
alignb 16
aff_mask:  resb 128
cg_buf:    resb 128
cg_path:   resb 256
cpu_str:   resb 128
; =====================================================================
;  ЧАСТЬ 2: старт, CLI, операторный цикл интерпретатора
; =====================================================================
section .rodata
e_extra: db "лишние символы в конце оператора"
e_extra_len equ $-e_extra

section .text
global _start

; --- точка входа Linux ---
_start:
    mov rax, [rsp]          ; argc
    mov [argc_v], rax
    lea rdx, [rsp+8]        ; &argv[0]
    mov [argv0], rdx
    cmp rax, 2
    jl .noargs
    mov rax, [rsp+16]       ; argv[1]
    mov [argv1], rax
    cmp qword [rsp], 3
    jl .noargv2
    mov rax, [rsp+24]       ; argv[2]
    mov [argv2], rax
.noargv2:
.noargs:
    ; --- NEIRO_NCPU: [rsp]=argc, argv[argc+1]=NULL, далее envp ---
    lea r8, [rsp+8]
    mov rcx, [rsp]
    lea r8, [r8 + rcx*8 + 8]
    mov [envp_ptr], r8
.env_scan:
    mov rdi, [r8]
    test rdi, rdi
    jz .env_done
    lea r9, [env_ncpu_name]
    xor ecx, ecx
.env_cmp:
    cmp rcx, env_ncpu_name_len
    je .env_match
    mov al, [r9+rcx]
    cmp al, [rdi+rcx]
    jne .env_next
    inc rcx
    jmp .env_cmp
.env_match:
    add rdi, env_ncpu_name_len
    call parse_u64
    mov [ncpu_cap], rax
    jmp .env_done
.env_next:
    add r8, 8
    jmp .env_scan
.env_done:
    and rsp, -16
    mov [stack_top], rsp
    call detect_cpu         ; AVX2/FMA: выбрать быстрый matmul
    call main_prog
    ; main_prog не возвращается

; =====================================================================
;  main_prog — диспетчер командной строки
; =====================================================================
main_prog:
    cmp qword [argc_v], 2
    jl .usage
    ; сравнить argv[1] со словами version / upgrade / hint
    mov rdi, [argv1]
    call strlen_c
    mov rsi, rax            ; длина argv[1]
    mov rdi, [argv1]
    mov rdx, cli_version
    mov rcx, cli_version_len
    call name_eq
    test rax, rax
    jnz .version
    mov rdi, [argv1]
    call strlen_c
    mov rsi, rax
    mov rdi, [argv1]
    mov rdx, cli_upgrade
    mov rcx, cli_upgrade_len
    call name_eq
    test rax, rax
    jnz .upgrade
    mov rdi, [argv1]
    call strlen_c
    mov rsi, rax
    mov rdi, [argv1]
    mov rdx, cli_hint
    mov rcx, cli_hint_len
    call name_eq
    test rax, rax
    jnz .hint
    mov rdi, [argv1]
    call strlen_c
    mov rsi, rax
    mov rdi, [argv1]
    mov rdx, cli_bench
    mov rcx, cli_bench_len
    call name_eq
    test rax, rax
    jnz .bench
    mov rdi, [argv1]
    call strlen_c
    mov rsi, rax
    mov rdi, [argv1]
    mov rdx, cli_archive
    mov rcx, cli_archive_len
    call name_eq
    test rax, rax
    jnz .archive
    mov rdi, [argv1]
    call strlen_c
    mov rsi, rax
    mov rdi, [argv1]
    mov rdx, cli_eman
    mov rcx, cli_eman_len
    call name_eq
    test rax, rax
    jnz .eman
    mov rdi, [argv1]
    call strlen_c
    mov rsi, rax
    mov rdi, [argv1]
    mov rdx, cli_ui
    mov rcx, cli_ui_len
    call name_eq
    test rax, rax
    jnz .ui
    mov rdi, [argv1]
    call strlen_c
    mov rsi, rax
    mov rdi, [argv1]
    mov rdx, cli_self
    mov rcx, cli_self_len
    call name_eq
    test rax, rax
    jnz .self
    ; иначе — это имя файла программы
    mov rdi, [argv1]
    call run_file
.usage:
    mov rdi, s_usage
    mov rsi, s_usage_len
    call die_plain
.version:
    mov rdi, s_banner
    mov rsi, s_banner_len
    call print_str
    jmp exit_ok
.upgrade:
    lea rdi, [tool_upgrade]
    xor esi, esi
    cmp qword [argc_v], 3
    jl .upg_run
    mov rsi, [argv2]
.upg_run:
    call run_tool
.hint:
    cmp qword [argc_v], 3
    jl .hintneed
    call hint_cmd
    jmp exit_ok
.hintneed:
    mov rdi, hint_need
    mov rsi, hint_need_len
    call print_str
    jmp exit_ok
.bench:
    call bench_cmd
    jmp exit_ok
.ui:
    lea rdi, [ui_rel]
    xor esi, esi
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .uimissing
    mov edi, eax
    mov rax, SYS_CLOSE
    syscall
    lea rdi, [ui_rel]
    call run_file
.uimissing:
    mov rdi, ui_missing
    mov rsi, ui_missing_len
    call print_str
    jmp exit_ok
.archive:
    lea rdi, [tool_archive]
    xor esi, esi
    cmp qword [argc_v], 3
    jl .arch_run
    mov rsi, [argv2]
.arch_run:
    call run_tool
.eman:
    lea rdi, [tool_eman]
    xor esi, esi
    cmp qword [argc_v], 3
    jl .eman_run
    mov rsi, [argv2]
.eman_run:
    call run_tool
.self:
    lea rdi, [tool_self]
    xor esi, esi
    cmp qword [argc_v], 3
    jl .self_run
    mov rsi, [argv2]
.self_run:
    call run_tool

exit_ok:
    mov rax, SYS_EXIT
    xor edi, edi
    syscall

; =====================================================================
;  hint_cmd — подсказки «задача словами -> каркас на neiro»
; =====================================================================
hint_cmd:
    push rbx
    mov rbx, [argv2]
    ; длина строки запроса
    mov rdi, rbx
    call strlen_c
    mov rsi, rax            ; длина
    mov rdi, rbx            ; ptr
    mov rdx, hk_xor
    mov rcx, hk_xor_len
    call find_sub
    test rax, rax
    jnz .xor
    mov rdi, rbx
    call strlen_c
    mov rsi, rax
    mov rdi, rbx
    mov rdx, hk_mat2
    mov rcx, hk_mat2_len
    call find_sub
    test rax, rax
    jnz .mat
    mov rdi, rbx
    call strlen_c
    mov rsi, rax
    mov rdi, rbx
    mov rdx, hk_mat
    mov rcx, hk_mat_len
    call find_sub
    test rax, rax
    jnz .mat
    mov rdi, rbx
    call strlen_c
    mov rsi, rax
    mov rdi, rbx
    mov rdx, hk_train
    mov rcx, hk_train_len
    call find_sub
    test rax, rax
    jnz .train
    mov rdi, rbx
    call strlen_c
    mov rsi, rax
    mov rdi, rbx
    mov rdx, hk_rnd
    mov rcx, hk_rnd_len
    call find_sub
    test rax, rax
    jnz .rnd
    ; не найдено
    mov rdi, hint_none
    mov rsi, hint_none_len
    call print_str
    pop rbx
    ret
.xor:
    mov rdi, ht_xor
    mov rsi, ht_xor_len
    call print_str
    pop rbx
    ret
.mat:
    mov rdi, ht_mat
    mov rsi, ht_mat_len
    call print_str
    pop rbx
    ret
.train:
    mov rdi, ht_train
    mov rsi, ht_train_len
    call print_str
    pop rbx
    ret
.rnd:
    mov rdi, ht_rnd
    mov rsi, ht_rnd_len
    call print_str
    pop rbx
    ret

; =====================================================================
;  run_tool(rdi = скрипт, rsi = необязательный аргумент или 0)
;  Запускает /bin/sh <скрипт> [аргумент]; выходит с кодом скрипта.
; =====================================================================
run_tool:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    lea rax, [sh_path]
    mov [up_argv], rax
    mov [up_argv+8], rbx
    mov [up_argv+16], r12
    mov qword [up_argv+24], 0
    mov rax, SYS_FORK
    syscall
    test rax, rax
    js .fail
    jz .child
    mov rdi, rax
    lea rsi, [wait_status]
    xor edx, edx
    xor r10d, r10d
    mov rax, SYS_WAIT4
    syscall
    mov rax, [wait_status]
    shr rax, 8
    and rax, 0xff
    mov rdi, rax
    mov rax, SYS_EXIT
    syscall
.child:
    lea rdi, [sh_path]
    lea rsi, [up_argv]
    mov rdx, [envp_ptr]
    mov rax, SYS_EXECVE
    syscall
    mov rax, SYS_EXIT
    mov edi, 127
    syscall
.fail:
    mov rdi, e_execfail
    mov rsi, e_execfail_len
    call die_lin

; =====================================================================
;  bench_now -> xmm0 = секунды с эпохи
; =====================================================================
bench_now:
    mov rax, SYS_CLOCK
    xor edi, edi
    lea rsi, [tspec]
    syscall
    cvtsi2sd xmm0, [tspec]
    cvtsi2sd xmm1, [tspec+8]
    divsd xmm1, [c_1e9]
    addsd xmm0, xmm1
    ret

; =====================================================================
;  bench_cmd — замер matmul по размерам 64..512 и N=1..effective
; =====================================================================
bench_cmd:
    push rbp
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov qword [pool_hits], 0
    mov qword [pool_misses], 0
    ; --- v0.5 R0: ресурсы до замеров (cpuinfo() + ncpu()) ---
    mov rdi, cpuinfo_lbl
    mov rsi, cpuinfo_lbl_len
    call print_str
    call cpuinfo_build
    lea rdi, [cpu_str]
    mov rsi, rax
    call print_str
    mov rdi, b_nl
    mov rsi, b_nl_len
    call print_str
    mov rdi, ncpu_lbl
    mov rsi, ncpu_lbl_len
    call print_str
    call cpu_detect
    mov rax, [cpu_eff]
    mov [bench_nmax], rax
    call print_int64
    mov rdi, b_nl
    mov rsi, b_nl_len
    call print_str
    mov qword [mp_force_n], 1
.nloop:
    lea r12, [bench_sizes]
    mov r13, bench_nsizes
    mov qword [bench_idx], 0
.loop:
    mov qword [mp_n], 1      ; G6.0: сброс, если параллельный путь не сработает
    mov rbp, [r12]             ; n
    ; A = n×n, заполнена 0.5
    mov rdi, rbp
    mov rsi, rbp
    call mkmatrix
    mov r14, rax
    mov rcx, rbp
    imul rcx, rbp
    lea rdi, [r14+16]
    movsd xmm0, [c_h]
.fillA:
    test rcx, rcx
    jz .filledA
    movsd [rdi], xmm0
    add rdi, 8
    dec rcx
    jmp .fillA
.filledA:
    ; B = n×n
    mov rdi, rbp
    mov rsi, rbp
    call mkmatrix
    mov r15, rax
    mov rcx, rbp
    imul rcx, rbp
    lea rdi, [r15+16]
    movsd xmm0, [c_h]
.fillB:
    test rcx, rcx
    jz .warmup
    movsd [rdi], xmm0
    add rdi, 8
    dec rcx
    jmp .fillB
.warmup:
    mov rbx, BENCH_WARMUP
.warm:
    mov qword [cb_argc], 2
    mov rdi, r14
    call push_mat
    mov rdi, r15
    call push_mat
    call b_matmul
    call .drop_mat
    dec rbx
    jnz .warm
    ; N замеров
    xor ebx, ebx
.rep:
    call bench_now
    movsd [bench_t0], xmm0
    mov qword [cb_argc], 2
    mov rdi, r14
    call push_mat
    mov rdi, r15
    call push_mat
    call b_matmul
    call .drop_mat
    call bench_now
    subsd xmm0, [bench_t0]
    lea rax, [bench_times]
    movsd [rax+rbx*8], xmm0
    inc rbx
    cmp rbx, BENCH_REPS
    jl .rep
    ; сортировка вставками по возрастанию
    lea r8, [bench_times]
    mov r9, 1
.sort_i:
    cmp r9, BENCH_REPS
    jge .sorted
    movsd xmm0, [r8+r9*8]
    mov r10, r9
    dec r10
.sort_j:
    test r10, r10
    js .insert
    movsd xmm1, [r8+r10*8]
    comisd xmm1, xmm0
    jbe .insert
    lea rax, [r10+1]
    movsd [r8+rax*8], xmm1
    dec r10
    jmp .sort_j
.insert:
    lea rax, [r10+1]
    movsd [r8+rax*8], xmm0
    inc r9
    jmp .sort_i
.sorted:
    movsd xmm1, [bench_times+16]   ; медиана 5 замеров
    movsd [bench_el], xmm1
    mov rax, rbp
    imul rax, rbp
    imul rax, rbp
    shl rax, 1
    cvtsi2sd xmm2, rax
    divsd xmm2, xmm1
    divsd xmm2, [c_1e9]
    movsd [bench_gf], xmm2
    ; N=1 — база для КПД
    cmp qword [mp_force_n], 1
    jne .no_base
    mov rcx, [bench_idx]
    movsd [bench_base + rcx*8], xmm2
.no_base:
    cvtsi2sd xmm3, rax
    movsd xmm4, xmm3
    divsd xmm4, [bench_times]      ; t_min -> gmax
    divsd xmm4, [c_1e9]
    movsd [bench_gmax], xmm4
    movsd xmm4, xmm3
    divsd xmm4, [bench_times+32]   ; t_max -> gmin
    divsd xmm4, [c_1e9]
    movsd [bench_gmin], xmm4
    ; печать: M=<m> N=<n> gflops=<g> [min..max] eff=<k> pool=<h>/<mi>
    mov rdi, b_m_lbl
    mov rsi, b_m_lbl_len
    call print_str
    mov rax, rbp
    call print_int64
    mov rdi, b_n_lbl
    mov rsi, b_n_lbl_len
    call print_str
    mov rax, [mp_force_n]
    call print_int64
    ; G6.0: фактическое число участников (mp_n после matmul, иначе 1)
    mov rdi, b_nused_lbl
    mov rsi, b_nused_lbl_len
    call print_str
    mov rax, [mp_n]
    test rax, rax
    jnz .nu_okp
    mov rax, 1
.nu_okp:
    call print_int64
    mov rdi, b_gfl
    mov rsi, b_gfl_len
    call print_str
    movsd xmm0, [bench_gf]
    mov edi, 2
    call print_double
    mov rdi, b_range_l
    mov rsi, b_range_l_len
    call print_str
    movsd xmm0, [bench_gmin]
    mov edi, 2
    call print_double
    mov rdi, b_range_d
    mov rsi, b_range_d_len
    call print_str
    movsd xmm0, [bench_gmax]
    mov edi, 2
    call print_double
    mov rdi, b_range_r
    mov rsi, b_range_r_len
    call print_str
    ; G6.0: КПД = speedup(N_used)/N_used; не печатать при M<96 или N_used==1
    cmp rbp, 96
    jl .no_eff
    mov rax, [mp_n]
    test rax, rax
    jnz .nu_eff
    mov rax, 1
.nu_eff:
    cmp rax, 1
    jle .no_eff
    mov rdi, b_eff
    mov rsi, b_eff_len
    call print_str
    mov rcx, [bench_idx]
    movsd xmm0, [bench_gf]
    divsd xmm0, [bench_base + rcx*8]
    mov rax, [mp_n]
    test rax, rax
    jnz .nu_eff2
    mov rax, 1
.nu_eff2:
    cvtsi2sd xmm1, rax
    divsd xmm0, xmm1
    mov edi, 2
    call print_double
.no_eff:
    mov rdi, b_pool
    mov rsi, b_pool_len
    call print_str
    mov rax, [pool_hits]
    call print_int64
    mov rdi, b_slash
    mov rsi, b_slash_len
    call print_str
    mov rax, [pool_misses]
    call print_int64
    mov rdi, b_nl
    mov rsi, b_nl_len
    call print_str
    inc qword [bench_idx]
    add r12, 8
    dec r13
    jnz .loop
    inc qword [mp_force_n]
    mov rax, [mp_force_n]
    cmp rax, [bench_nmax]
    jle .nloop
    mov qword [mp_force_n], 0
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret
.drop_mat:
    call pop_val
    cmp rax, TAG_MAT
    jne .dm_done
    test rdx, rdx
    jz .dm_done
    mov rdi, rdx
    call push_mat
    mov qword [cb_argc], 1
    call b_freem
    call pop_val
.dm_done:
    ret

; =====================================================================
;  run_file(rdi = имя файла) — загрузить и выполнить программу
; =====================================================================
run_file:
    push r12
    ; open(path, O_RDONLY)
    xor esi, esi
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .open_fail
    mov r12d, eax           ; fd
    ; read(fd, filebuf, FILEBUFSZ)
    mov edi, r12d
    mov rsi, filebuf
    mov edx, FILEBUFSZ
    mov rax, SYS_READ
    syscall
    test rax, rax
    js .read_fail
    mov [filesize], rax
    ; close(fd)
    mov edi, r12d
    mov rax, SYS_CLOSE
    syscall
    ; --- разбить на строки (заменяя \n и \r на 0) ---
    mov rcx, [filesize]     ; осталось байт
    mov rsi, filebuf        ; курсор
    xor rdi, rdi            ; nlines
.split:
    test rcx, rcx
    jz .split_done
    cmp rdi, MAXLINE
    jge .toomany
    mov [lines + rdi*8], rsi
    inc rdi
.scan:
    test rcx, rcx
    jz .split_done
    movzx eax, byte [rsi]
    cmp al, 10              ; \n
    je .eol
    cmp al, 13              ; \r
    je .eol
    inc rsi
    dec rcx
    jmp .scan
.eol:
    mov byte [rsi], 0
    inc rsi
    dec rcx
    jmp .split
.split_done:
    mov [nlines], rdi
    ; --- инициализация состояния ---
    mov qword [nvars], 0
    mov qword [valsp], 0
    mov qword [bsp], 0
    ; зерно ГПСЧ от счётчика тактов
    rdtsc
    shl rdx, 32
    or rax, rdx
    mov rdx, 88172645463325252
    xor rax, rdx
    test rax, rax
    jnz .seed_ok
    mov rax, 88172645463325252
.seed_ok:
    mov [rndstate], rax
    call prescan_funcs
    pop r12
    jmp rl_init
.open_fail:
    mov rdi, e_open
    mov rsi, e_open_len
    call die_plain
.read_fail:
    mov rdi, e_read
    mov rsi, e_read_len
    call die_plain
.toomany:
    mov rdi, e_manyline
    mov rsi, e_manyline_len
    call die_plain

; =====================================================================
;  prescan_funcs — найти объявления func и парные end
; =====================================================================
prescan_funcs:
    push rbx
    push rbp
    push r12
    push r13
    push r14
    push r15
    mov qword [nfuncs], 0
    xor r12, r12             ; индекс строки
.line:
    cmp r12, [nlines]
    jge .done
    mov [curline], r12
    mov rdi, [lines + r12*8]
    call tokenize
    cmp qword [ntoks], 3
    jl .next
    xor edi, edi
    call tok_at
    cmp qword [rax], T_ID
    jne .next
    mov rdi, [rax+8]
    mov rsi, [rax+16]
    mov rdx, kw_func
    mov rcx, kw_func_len
    call name_eq
    test rax, rax
    jnz .havefunc
    xor edi, edi
    call tok_at
    mov rdi, [rax+8]
    mov rsi, [rax+16]
    mov rdx, kw_func_ru
    mov rcx, kw_func_ru_len
    call name_eq
    test rax, rax
    jz .next
.havefunc:
    ; имя функции
    mov edi, 1
    call tok_at
    cmp qword [rax], T_ID
    jne .bad
    mov r13, [rax+8]
    mov r14, [rax+16]
    ; '('
    mov edi, 2
    call tok_at
    cmp qword [rax], T_OP
    jne .bad
    cmp qword [rax+24], OP_LP
    jne .bad
    ; параметры
    xor r15, r15             ; nparams
    mov rbx, 3
.ploop:
    mov rdi, rbx
    call tok_at
    cmp qword [rax], T_OP
    jne .pid
    cmp qword [rax+24], OP_RP
    je .pdone
    cmp qword [rax+24], OP_COMMA
    je .pcomma
    jmp .bad
.pid:
    cmp qword [rax], T_ID
    jne .bad
    cmp r15, MAXFNARG
    jge .bad
    mov rcx, [nfuncs]
    imul rcx, MAXFNARG*16
    mov rdx, r15
    shl rdx, 4
    add rcx, rdx
    lea r10, [fnp]
    mov rdx, [rax+8]
    mov [r10 + rcx], rdx
    mov rdx, [rax+16]
    mov [r10 + rcx + 8], rdx
    inc r15
    inc rbx
    jmp .ploop
.pcomma:
    inc rbx
    jmp .ploop
.pdone:
    ; найти парный end с учётом вложенности
    lea rbx, [r12+1]
    mov rbp, 1               ; глубина
.findend:
    cmp rbx, [nlines]
    jge .bad
    mov rdi, rbx
    call line_keyword
    cmp rax, 1
    je .dinc
    cmp rax, 2
    je .dinc
    cmp rax, 5
    je .dinc
    cmp rax, 4
    je .ddec
    jmp .fnext
.dinc:
    inc rbp
    jmp .fnext
.ddec:
    dec rbp
    jnz .fnext
    ; сохранить функцию
    mov rcx, [nfuncs]
    cmp rcx, MAXFN
    jge .toomany
    mov rdx, rcx
    imul rdx, 40
    lea r10, [fns]
    mov [r10 + rdx], r13
    mov [r10 + rdx + 8], r14
    mov [r10 + rdx + 16], r12
    mov [r10 + rdx + 24], rbx
    mov [r10 + rdx + 32], r15
    lea r10, [line_funcend]
    mov [r10 + r12*8], rbx
    inc qword [nfuncs]
    jmp .next
.fnext:
    inc rbx
    jmp .findend
.next:
    inc r12
    jmp .line
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
.bad:
    mov rdi, e_badfn
    mov rsi, e_badfn_len
    call die_lin
.toomany:
    mov rdi, e_toomanyfn
    mov rsi, e_toomanyfn_len
    call die_lin

; =====================================================================
;  func_find(rdi = имя, rsi = длина) -> rax = индекс | -1
; =====================================================================
func_find:
    xor r8, r8
.loop:
    cmp r8, [nfuncs]
    jge .none
    mov rcx, r8
    imul rcx, 40
    lea r10, [fns]
    mov rdx, [r10 + rcx + 8]   ; namelen
    cmp rdx, rsi
    jne .next
    mov r9, [r10 + rcx]        ; nameptr
    xor r11, r11
.cmp:
    cmp r11, rsi
    jge .found
    movzx eax, byte [r9 + r11]
    movzx edx, byte [rdi + r11]
    cmp eax, edx
    jne .next
    inc r11
    jmp .cmp
.found:
    mov rax, r8
    ret
.next:
    inc r8
    jmp .loop
.none:
    mov rax, -1
    ret

; =====================================================================
;  exec_func(rdi = первая строка тела, rsi = строка end)
; =====================================================================
exec_func:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, [curline]
    mov [curline], r12
.loop:
    mov rax, [curline]
    cmp rax, r13
    jge .implicit
    call exec_line
    cmp qword [ret_flag], 0
    jne .fin
    inc qword [curline]
    jmp .loop
.implicit:
    mov qword [ret_flag], 1
    mov qword [ret_tag], TAG_NUM
    mov qword [ret_val], 0
.fin:
    mov [curline], rbx
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  call_user(rdi = индекс функции, rsi = argc); аргументы — на ostack
; =====================================================================
call_user:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi               ; индекс функции
    mov r13, rsi               ; argc
    ; проверка арности
    mov rcx, r12
    imul rcx, 40
    lea r10, [fns]
    cmp r13, [r10 + rcx + 32]
    jne .badargs
    ; глубина рекурсии
    inc qword [call_depth]
    cmp qword [call_depth], MAXDEPTH
    ja .deep
    ; --- сохранить только занятые записи (R3.4) ---
    ; toks: ntoks * 32
    mov rax, [ntoks]
    shl rax, 2                 ; qwords
    mov rcx, rax
    shl rax, 3                 ; bytes
    sub rsp, rax
    mov r14, rsp
    lea rsi, [toks]
    mov rdi, r14
    rep movsq
    ; vars: nvars * 32
    mov rax, [nvars]
    shl rax, 2
    mov rcx, rax
    shl rax, 3
    sub rsp, rax
    mov r15, rsp
    lea rsi, [vars]
    mov rdi, r15
    rep movsq
    ; bstack: bsp * 16
    mov rax, [bsp]
    shl rax, 1
    mov rcx, rax
    shl rax, 3
    sub rsp, rax
    mov rdi, rsp
    lea rsi, [bstack]
    rep movsq
    ; --- сохранить скаляры ---
    push qword [curline]
    push qword [tokpos]
    push qword [ntoks]
    push qword [bsp]
    push qword [nvars]
    push qword [ret_flag]
    push qword [ret_tag]
    push qword [ret_val]
    ; --- новая область видимости ---
    mov qword [nvars], 0
    mov qword [ret_flag], 0
    mov qword [bsp], 0
    ; --- связать параметры (аргументы снимаются с ostack) ---
    mov rbx, r13
.bind:
    test rbx, rbx
    jz .bound
    dec rbx
    mov rcx, r12
    imul rcx, MAXFNARG*16
    mov rdx, rbx
    shl rdx, 4
    add rcx, rdx
    lea r10, [fnp]
    mov rdi, [r10 + rcx]
    mov rsi, [r10 + rcx + 8]
    call pop_val               ; rax = tag, rdx = val
    call var_set
    jmp .bind
.bound:
    ; valsp сохраняем уже после снятия аргументов
    push qword [valsp]
    ; --- выполнить тело ---
    mov rcx, r12
    imul rcx, 40
    lea r10, [fns]
    mov rdi, [r10 + rcx + 16]
    inc rdi
    mov rsi, [r10 + rcx + 24]
    call exec_func
    ; --- забрать результат до восстановления ---
    mov r13, [ret_tag]
    mov rbx, [ret_val]
    ; --- восстановить скаляры (обратный порядок) ---
    pop qword [valsp]
    pop qword [ret_val]
    pop qword [ret_tag]
    pop qword [ret_flag]
    pop qword [nvars]
    pop qword [bsp]
    pop qword [ntoks]
    pop qword [tokpos]
    pop qword [curline]
    ; --- восстановить bstack (bsp записей) ---
    mov rax, [bsp]
    shl rax, 1
    mov rcx, rax
    shl rax, 3
    mov rsi, rsp
    lea rdi, [bstack]
    rep movsq
    add rsp, rax
    ; --- восстановить vars (nvars записей) ---
    mov rax, [nvars]
    shl rax, 2
    mov rcx, rax
    shl rax, 3
    mov rsi, rsp
    lea rdi, [vars]
    rep movsq
    add rsp, rax
    ; --- восстановить toks (ntoks записей) ---
    mov rax, [ntoks]
    shl rax, 2
    mov rcx, rax
    shl rax, 3
    mov rsi, rsp
    lea rdi, [toks]
    rep movsq
    add rsp, rax
    dec qword [call_depth]
    ; --- положить результат на ostack ---
    mov rdi, r13
    mov rsi, rbx
    call push_tv
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.badargs:
    mov rdi, e_args
    mov rsi, e_args_len
    call die_lin
.deep:
    mov rdi, e_deep
    mov rsi, e_deep_len
    call die_lin

; =====================================================================
;  Операторный цикл
; =====================================================================
rl_init:
    mov qword [curline], 0
rl_line:
    mov rax, [curline]
    cmp rax, [nlines]
    jge rl_done
    call exec_line
    inc qword [curline]
    jmp rl_line
rl_done:
    jmp exit_ok

; =====================================================================
;  exec_line — выполнить текущую строку (токенизация + диспетчер).
;  Возвращается через ret; curline меняют только сами обработчики.
; =====================================================================
exec_line:
    mov rax, [curline]
    mov rdi, [lines + rax*8]
    call tokenize
    cmp qword [ntoks], 0
    je .ret
    ; первый токен должен быть идентификатором
    xor edi, edi
    call tok_at
    cmp qword [rax], T_ID
    jne .badstmt
    mov rdi, [rax+8]        ; ptr слова
    mov rsi, [rax+16]       ; len слова
    mov rdx, kw_let
    mov rcx, kw_let_len
    call name_eq
    test rax, rax
    jnz h_let
    mov rdx, kw_let_ru
    mov rcx, kw_let_ru_len
    call name_eq
    test rax, rax
    jnz h_let
    mov rdx, kw_print
    mov rcx, kw_print_len
    call name_eq
    test rax, rax
    jnz h_print
    mov rdx, kw_print_ru
    mov rcx, kw_print_ru_len
    call name_eq
    test rax, rax
    jnz h_print
    mov rdx, kw_if
    mov rcx, kw_if_len
    call name_eq
    test rax, rax
    jnz h_if
    mov rdx, kw_if_ru
    mov rcx, kw_if_ru_len
    call name_eq
    test rax, rax
    jnz h_if
    mov rdx, kw_else
    mov rcx, kw_else_len
    call name_eq
    test rax, rax
    jnz h_else
    mov rdx, kw_else_ru
    mov rcx, kw_else_ru_len
    call name_eq
    test rax, rax
    jnz h_else
    mov rdx, kw_while
    mov rcx, kw_while_len
    call name_eq
    test rax, rax
    jnz h_while
    mov rdx, kw_while_ru
    mov rcx, kw_while_ru_len
    call name_eq
    test rax, rax
    jnz h_while
    mov rdx, kw_end
    mov rcx, kw_end_len
    call name_eq
    test rax, rax
    jnz h_end
    mov rdx, kw_end_ru
    mov rcx, kw_end_ru_len
    call name_eq
    test rax, rax
    jnz h_end
    mov rdx, kw_func
    mov rcx, kw_func_len
    call name_eq
    test rax, rax
    jnz h_func
    mov rdx, kw_func_ru
    mov rcx, kw_func_ru_len
    call name_eq
    test rax, rax
    jnz h_func
    mov rdx, kw_return
    mov rcx, kw_return_len
    call name_eq
    test rax, rax
    jnz h_return
    mov rdx, kw_return_ru
    mov rcx, kw_return_ru_len
    call name_eq
    test rax, rax
    jnz h_return
    mov rdx, kw_break
    mov rcx, kw_break_len
    call name_eq
    test rax, rax
    jnz h_break
    mov rdx, kw_break_ru
    mov rcx, kw_break_ru_len
    call name_eq
    test rax, rax
    jnz h_break
    ; выражение-оператор: вычислить и отбросить результат
    mov qword [tokpos], 0
    call eval_expr
    call pop_val
    ret
.badstmt:
    mov rdi, e_stmt1
    mov rsi, e_stmt1_len
    call die_lin
.ret:
    ret

; =====================================================================
;  Обработчики операторов
; =====================================================================

; --- let NAME = выражение ---
h_let:
    cmp qword [ntoks], 4
    jl .badname
    mov edi, 1
    call tok_at
    cmp qword [rax], T_ID
    jne .badname
    ; имя держим на стеке: eval_expr может вызвать функцию, а её let'ы
    ; используют те же глобальные ячейки
    mov rdx, [rax+8]
    push rdx                 ; ptr имени
    mov rdx, [rax+16]
    push rdx                 ; len имени
    mov edi, 2
    call tok_at
    cmp qword [rax], T_OP
    jne .badassign
    cmp qword [rax+24], OP_ASSIGN
    jne .badassign
    mov qword [tokpos], 3
    call eval_expr
    call chk_end
    call pop_val            ; rax = tag, rdx = val
    mov r8, rax             ; tag
    mov r9, rdx             ; val
    pop rsi                  ; len имени
    pop rdi                  ; ptr имени
    mov rax, r8
    mov rdx, r9
    call var_set
    ret
.badname:
    mov rdi, e_letname
    mov rsi, e_letname_len
    call die_lin
.badassign:
    mov rdi, e_assign
    mov rsi, e_assign_len
    call die_lin

; --- print арг, арг, ... (арг = строка или выражение) ---
h_print:
    mov qword [tokpos], 1
    cmp qword [ntoks], 1
    jle .nl
.ploop:
    mov rdi, [tokpos]
    call tok_at
    cmp qword [rax], T_STR
    je .str
    call eval_expr
    call pop_val            ; rax = tag, rdx = val (xmm0 = число)
    cmp rax, TAG_MAT
    je .mat
    cmp rax, TAG_STR
    je .strval
    mov edi, 6              ; точность 6 знаков
    call print_double
    jmp .sep
.mat:
    mov rdi, rdx
    call print_matrix
    jmp .sep
.strval:
    mov rdi, rdx
    add rdi, 8
    mov rsi, [rdx]
    call print_str
    jmp .sep
.str:
    mov rdi, [rax+8]
    mov rsi, [rax+16]
    call print_str
    inc qword [tokpos]
.sep:
    mov rax, [tokpos]
    cmp rax, [ntoks]
    jge .nl
    mov rdi, [tokpos]
    call tok_at
    cmp qword [rax], T_OP
    jne .badsep
    cmp qword [rax+24], OP_COMMA
    jne .badsep
    inc qword [tokpos]
    call print_space
    jmp .ploop
.nl:
    call print_nl
    ret
.badsep:
    mov rdi, e_commarp
    mov rsi, e_commarp_len
    call die_lin

; --- if выражение / else / end ---
h_if:
    mov qword [tokpos], 1
    call eval_expr
    call chk_end
    call pop_num             ; xmm0 = условие
    ucomisd xmm0, [c_0]
    jne .true
    ; ложь: пропустить до else или end
    mov rdi, [curline]
    inc rdi
    mov esi, 1
    call skip_forward       ; rax = целевая строка
    mov [cur_op2], rax      ; rbx не трогаем: он принадлежит вызывающему
    mov rdi, rax
    call line_keyword
    cmp rax, 3              ; else?
    je .to_else
    ; целиком до end: блок не открываем, продолжаем после end
    mov rax, [cur_op2]
    mov [curline], rax
    ret
.to_else:
    ; продолжить после else; блок откроем для его end
    mov rax, [cur_op2]
    mov [curline], rax
    mov rdi, BLK_IF
    mov rsi, rax
    call blk_push
    ret
.true:
    mov rdi, BLK_IF
    mov rsi, [curline]
    call blk_push
    ret

; --- else ---
h_else:
    mov rax, [bsp]
    test rax, rax
    jz .bad
    dec rax
    lea r10, [bstack]
    lea r8, [rax+rax]
    cmp qword [r10 + r8*8], BLK_IF
    jne .bad
    ; ветка then выполнена: пропустить до end и вытолкнуть блок
    mov rdi, [curline]
    inc rdi
    xor esi, esi
    call skip_forward
    mov [curline], rax
    call blk_pop
    ret
.bad:
    mov rdi, e_aloneelse
    mov rsi, e_aloneelse_len
    call die_lin

; --- end ---
h_end:
    call blk_pop             ; rax = kind, rdx = line
    cmp rax, BLK_WHILE
    je .while
    ret
.while:
    mov [curline], rdx
    dec qword [curline]
    ret

; --- while выражение ---
h_while:
    mov qword [tokpos], 1
    call eval_expr
    call chk_end
    call pop_num
    ucomisd xmm0, [c_0]
    jne .true
    mov rdi, [curline]
    inc rdi
    xor esi, esi
    call skip_forward
    mov [curline], rax
    ret
.true:
    mov rdi, BLK_WHILE
    mov rsi, [curline]
    call blk_push
    ret

; --- func NAME(...) — на верхнем уровне пропустить объявление ---
h_func:
    mov rax, [curline]
    lea r10, [line_funcend]
    mov rdx, [r10 + rax*8]
    test rdx, rdx
    jz .bad
    mov [curline], rdx
    ret
.bad:
    mov rdi, e_badfn
    mov rsi, e_badfn_len
    call die_lin

; --- return [выражение] ---
h_return:
    cmp qword [call_depth], 0
    jle .bad
    cmp qword [ntoks], 1
    jle .zero
    mov qword [tokpos], 1
    call eval_expr
    call chk_end
    call pop_val
    mov [ret_tag], rax
    mov [ret_val], rdx
    mov qword [ret_flag], 1
    ret
.zero:
    mov qword [ret_tag], TAG_NUM
    mov qword [ret_val], 0
    mov qword [ret_flag], 1
    ret
.bad:
    mov rdi, e_retout
    mov rsi, e_retout_len
    call die_lin

; --- break — выйти из ближайшего while ---
h_break:
    mov rcx, [bsp]
    test rcx, rcx
    jz .bad
.find:
    dec rcx
    lea r10, [bstack]
    mov rdx, rcx
    add rdx, rdx
    cmp qword [r10 + rdx*8], BLK_WHILE
    je .found
    test rcx, rcx
    jnz .find
    jmp .bad
.found:
    mov [brk_idx], rcx
    mov rdx, rcx
    add rdx, rdx
    lea r10, [bstack]
    mov rax, [r10 + rdx*8 + 8]   ; строка while
    lea rdi, [rax+1]
    xor esi, esi
    call skip_forward            ; rax = строка end этого while
    mov rdx, [brk_idx]
    mov [bsp], rdx               ; снять while и все блоки выше
    mov [curline], rax
    ret
.bad:
    mov rdi, e_brkout
    mov rsi, e_brkout_len
    call die_lin

; =====================================================================
;  chk_end — выражение должно было дойти до конца строки
; =====================================================================
chk_end:
    mov rax, [tokpos]
    cmp rax, [ntoks]
    je .ok
    mov rdi, e_extra
    mov rsi, e_extra_len
    call die_lin
.ok:
    ret

; =====================================================================
;  blk_push(rdi = kind, rsi = line) / blk_pop -> rax=kind, rdx=line
; =====================================================================
blk_push:
    mov rax, [bsp]
    cmp rax, MAXBLK
    jge .over
    lea r10, [bstack]
    lea r8, [rax+rax]       ; *16 через *2 и масштаб 8
    mov [r10 + r8*8], rdi
    mov [r10 + r8*8 + 8], rsi
    inc qword [bsp]
    ret
.over:
    mov rdi, e_bstk
    mov rsi, e_bstk_len
    call die_lin

blk_pop:
    mov rax, [bsp]
    test rax, rax
    jz .under
    dec rax
    mov [bsp], rax
    lea r10, [bstack]
    lea r8, [rax+rax]
    mov rdx, [r10 + r8*8 + 8]
    mov rax, [r10 + r8*8]
    ret
.under:
    mov rdi, e_aloneend
    mov rsi, e_aloneend_len
    call die_lin

; =====================================================================
;  skip_forward(rdi = строка начала поиска, esi = 1 если нужен else)
;  -> rax = индекс строки-цели (else на глубине 1 или end)
; =====================================================================
skip_forward:
    push rbx
    push r12
    push r13
    mov r12, 1               ; глубина
    mov rbx, rdi             ; текущая строка
    mov r13, rsi             ; флаг want_else
.loop:
    cmp rbx, [nlines]
    jge .lost
    mov rdi, rbx
    call line_keyword        ; 1=if 2=while 3=else 4=end 0=иначе
    cmp rax, 1
    je .inc
    cmp rax, 2
    je .inc
    cmp rax, 5
    je .inc
    cmp rax, 4
    je .end
    cmp rax, 3
    je .else
    jmp .next
.inc:
    inc r12
    jmp .next
.end:
    dec r12
    jnz .next
    mov rax, rbx
    jmp .fin
.else:
    test r13, r13
    jz .next
    cmp r12, 1
    jne .next
    mov rax, rbx
    jmp .fin
.next:
    inc rbx
    jmp .loop
.lost:
    mov rdi, e_nolend
    mov rsi, e_nolend_len
    call die_lin
.fin:
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  line_keyword(rdi = индекс строки) -> rax: 1=if 2=while 3=else 4=end 0=нет
; =====================================================================
line_keyword:
    mov rsi, [lines + rdi*8]
    ; пропустить пробелы и табы
.sp:
    movzx eax, byte [rsi]
    cmp al, ' '
    je .adv
    cmp al, 9
    je .adv
    jmp .word
.adv:
    inc rsi
    jmp .sp
.word:
    ; скопировать первое слово в tmpdec
    lea r10, [tmpdec]
    xor edx, edx            ; длина слова
.cl:
    movzx eax, byte [rsi]
    movzx edi, al
    call is_idchar
    test rax, rax
    jz .cdone
    movzx eax, byte [rsi]
    mov [r10], al
    inc r10
    inc rsi
    inc rdx
    jmp .cl
.cdone:
    test rdx, rdx
    jz .none
    mov [lk_wlen], rdx       ; длину слова храним в памяти: rdx занят name_eq
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_if
    mov rcx, kw_if_len
    call name_eq
    test rax, rax
    jnz .is_if
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_if_ru
    mov rcx, kw_if_ru_len
    call name_eq
    test rax, rax
    jnz .is_if
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_while
    mov rcx, kw_while_len
    call name_eq
    test rax, rax
    jnz .is_while
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_while_ru
    mov rcx, kw_while_ru_len
    call name_eq
    test rax, rax
    jnz .is_while
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_else
    mov rcx, kw_else_len
    call name_eq
    test rax, rax
    jnz .is_else
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_else_ru
    mov rcx, kw_else_ru_len
    call name_eq
    test rax, rax
    jnz .is_else
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_end
    mov rcx, kw_end_len
    call name_eq
    test rax, rax
    jnz .is_end
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_end_ru
    mov rcx, kw_end_ru_len
    call name_eq
    test rax, rax
    jnz .is_end
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_func
    mov rcx, kw_func_len
    call name_eq
    test rax, rax
    jnz .is_func
    mov rdi, tmpdec
    mov rsi, [lk_wlen]
    mov rdx, kw_func_ru
    mov rcx, kw_func_ru_len
    call name_eq
    test rax, rax
    jnz .is_func
.none:
    xor eax, eax
    ret
.is_if:
    mov eax, 1
    ret
.is_while:
    mov eax, 2
    ret
.is_else:
    mov eax, 3
    ret
.is_end:
    mov eax, 4
    ret
.is_func:
    mov eax, 5
    ret
; =====================================================================
;  ЧАСТЬ 3: лексер, парсер выражений, стек значений, переменные
; =====================================================================
section .rodata
e_manyvar: db "слишком много переменных"
e_manyvar_len equ $-e_manyvar

section .bss
nulltok: resb 32              ; «пустой» токен (type=0) для конца строки
p_id_ptr: resq 1              ; имя при разборе вызова/переменной (не трогать s_id_ptr!)
p_id_len: resq 1

section .text

; =====================================================================
;  Токены: {type, ptr, len, val} по 32 байта
; =====================================================================

; tok_at(rdi = индекс) -> rax = адрес токена (без проверки границ!)
tok_at:
    lea rdi, [rdi+rdi]
    lea rdi, [rdi+rdi]        ; idx*4
    lea rax, [toks + rdi*8]
    ret

; tok_cur -> rax = адрес токена на позиции tokpos (или пустой токен)
tok_cur:
    mov rax, [tokpos]
    cmp rax, [ntoks]
    jge .null
    mov rdx, rax
    add rdx, rdx
    add rdx, rdx
    lea rax, [toks + rdx*8]
    ret
.null:
    lea rax, [nulltok]
    ret

; tok_peek -> rax = адрес токена на позиции tokpos+1 (или пустой токен)
tok_peek:
    mov rax, [tokpos]
    inc rax
    cmp rax, [ntoks]
    jge .null
    mov rdx, rax
    add rdx, rdx
    add rdx, rdx
    lea rax, [toks + rdx*8]
    ret
.null:
    lea rax, [nulltok]
    ret

; tok_add(rdi = type, rsi = ptr, rdx = len, rcx = val)
tok_add:
    mov rax, [ntoks]
    cmp rax, MAXTOK
    jge .over
    mov r8, rax
    add r8, r8
    add r8, r8              ; idx*4
    lea r9, [toks]
    mov [r9 + r8*8 + 0], rdi
    mov [r9 + r8*8 + 8], rsi
    mov [r9 + r8*8 + 16], rdx
    mov [r9 + r8*8 + 24], rcx
    inc qword [ntoks]
    ret
.over:
    mov rdi, e_manytok
    mov rsi, e_manytok_len
    call die_lin

; =====================================================================
;  tokenize(rdi = строка, ASCIIZ) — разбор строки на токены
; =====================================================================
tokenize:
    push rbx
    push r12
    mov qword [ntoks], 0
    mov r12, rdi             ; курсор
.scan:
    movzx eax, byte [r12]
    cmp al, ' '
    je .blank
    cmp al, 9                ; табуляция
    je .blank
    jmp .have
.blank:
    inc r12
    jmp .scan
.have:
    test al, al
    jz .fin
    cmp al, '#'
    je .fin
    cmp al, '.'
    je .num
    cmp al, '0'
    jb .chk_id
    cmp al, '9'
    jbe .num
.chk_id:
    cmp al, '"'
    je .str
    movzx edi, al
    call is_idstart
    test rax, rax
    jnz .id
    jmp .op
.num:
    mov rbx, r12             ; начало числа
.nloop:
    movzx eax, byte [r12]
    cmp al, '0'
    jb .nchk
    cmp al, '9'
    jbe .nadv
.nchk:
    cmp al, '.'
    je .nadv
    cmp al, 'e'
    je .nexp
    cmp al, 'E'
    je .nexp
    jmp .ndone
.nexp:
    inc r12
    movzx eax, byte [r12]
    cmp al, '+'
    je .nexpsign
    cmp al, '-'
    jne .nexpdig
.nexpsign:
    inc r12
.nexpdig:
    movzx eax, byte [r12]
    cmp al, '0'
    jb .ndone
    cmp al, '9'
    ja .ndone
    inc r12
    jmp .nexpdig
.nadv:
    inc r12
    jmp .nloop
.ndone:
    mov rdx, r12
    sub rdx, rbx             ; длина
    mov rdi, rbx
    mov rsi, rdx
    call str2d               ; xmm0 = значение
    movq rcx, xmm0
    mov rdi, T_NUM
    mov rsi, rbx
    mov rdx, r12
    sub rdx, rbx
    call tok_add
    jmp .scan
.id:
    mov rbx, r12
.iloop:
    movzx eax, byte [r12]
    movzx edi, al
    call is_idchar
    test rax, rax
    jz .idone
    inc r12
    jmp .iloop
.idone:
    mov rdi, T_ID
    mov rsi, rbx
    mov rdx, r12
    sub rdx, rbx
    xor ecx, ecx
    call tok_add
    jmp .scan
.str:
    inc r12                  ; пропустить открывающую кавычку
    mov rbx, r12
.sloop:
    movzx eax, byte [r12]
    test al, al
    jz .sunterm
    cmp al, '"'
    je .sdone
    inc r12
    jmp .sloop
.sdone:
    mov rdi, T_STR
    mov rsi, rbx
    mov rdx, r12
    sub rdx, rbx
    xor ecx, ecx
    call tok_add
    inc r12                  ; пропустить закрывающую кавычку
    jmp .scan
.sunterm:
    mov rdi, e_unterm
    mov rsi, e_unterm_len
    call die_lin
.op:
    movzx eax, byte [r12]
    inc r12                  ; первый символ оператора съеден
    cmp al, '+'
    je .k1
    cmp al, '-'
    je .k2
    cmp al, '*'
    je .k3
    cmp al, '/'
    je .k4
    cmp al, '%'
    je .k5
    cmp al, '('
    je .k13
    cmp al, ')'
    je .k14
    cmp al, ','
    je .k15
    cmp al, '='
    je .eq
    cmp al, '!'
    je .bang
    cmp al, '<'
    je .lt
    cmp al, '>'
    je .gt
    jmp .badch
.k1:  mov ecx, OP_PLUS
      jmp .kpush
.k2:  mov ecx, OP_MINUS
      jmp .kpush
.k3:  mov ecx, OP_STAR
      jmp .kpush
.k4:  mov ecx, OP_SLASH
      jmp .kpush
.k5:  mov ecx, OP_MOD
      jmp .kpush
.k13: mov ecx, OP_LP
      jmp .kpush
.k14: mov ecx, OP_RP
      jmp .kpush
.k15: mov ecx, OP_COMMA
      jmp .kpush
.kpush:
    mov rdi, T_OP
    xor esi, esi
    xor edx, edx
    call tok_add
    jmp .scan
.eq:
    cmp byte [r12], '='
    jne .k6
    inc r12
    mov ecx, OP_EQ
    jmp .kpush
.k6:  mov ecx, OP_ASSIGN
      jmp .kpush
.bang:
    cmp byte [r12], '='
    jne .badch
    inc r12
    mov ecx, OP_NE
    jmp .kpush
.lt:
    cmp byte [r12], '='
    jne .k9
    inc r12
    mov ecx, OP_LE
    jmp .kpush
.k9:  mov ecx, OP_LT
      jmp .kpush
.gt:
    cmp byte [r12], '='
    jne .k11
    inc r12
    mov ecx, OP_GE
    jmp .kpush
.k11: mov ecx, OP_GT
      jmp .kpush
.badch:
    mov rdi, e_badchar
    mov rsi, e_badchar_len
    call die_lin
.fin:
    pop r12
    pop rbx
    ret

; =====================================================================
;  str2d(rdi = ptr, rsi = len) -> xmm0 = значение
;  Поддерживает десятичную запись и экспоненту: 1, 2.5, .5, 1e-3, 2E6
; =====================================================================
str2d:
    push rbx
    push r12
    push r13
    push r14
    xor r8, r8               ; мантисса (все цифры подряд)
    xor r9, r9               ; число цифр после точки
    xor r10, r10             ; значение экспоненты
    xor r11, r11             ; знак экспоненты: 1 = минус
    xor ecx, ecx             ; состояние: 0=целое 1=дробь 2=эксп 3=знак эксп
    mov r12, rdi
    mov r13, rsi
.loop:
    test r13, r13
    jz .fin
    movzx eax, byte [r12]
    cmp al, '.'
    je .dot
    cmp al, 'e'
    je .expmark
    cmp al, 'E'
    je .expmark
    cmp al, '+'
    je .plus
    cmp al, '-'
    je .minus
    sub eax, '0'
    cmp ecx, 2
    jae .expdigit
    imul r8, r8, 10
    add r8, rax
    cmp ecx, 1
    jne .next
    inc r9
    jmp .next
.expdigit:
    imul r10, r10, 10
    add r10, rax
    jmp .next
.dot:
    mov ecx, 1
    jmp .next
.expmark:
    mov ecx, 2
    jmp .next
.plus:
    mov ecx, 3
    jmp .next
.minus:
    mov ecx, 3
    mov r11, 1
.next:
    inc r12
    dec r13
    jmp .loop
.fin:
    test r11, r11
    jz .exp_pos
    neg r10
.exp_pos:
    sub r9, r10              ; scale = дробные_цифры - экспонента
    cvtsi2sd xmm0, r8
    test r9, r9
    jz .done
    js .mul
.divl:
    divsd xmm0, [c_10]
    dec r9
    jnz .divl
    jmp .done
.mul:
    neg r9
.mull:
    mulsd xmm0, [c_10]
    dec r9
    jnz .mull
.done:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  str_new(rdi = байты, rsi = длина) -> rax = {len:u64, bytes..., 0}
;  Строки неизменяемы и живут до конца процесса (арена).
; =====================================================================
str_new:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi               ; src
    mov r12, rsi               ; len
    mov r13, r12
    add r13, 9                 ; заголовок 8 + терминатор 1
    mov r14, [str_arena_ptr]
    test r14, r14
    jnz .have
    mov rdi, STRARENA
    call str_chunk_new
    mov r14, [str_arena_ptr]
.have:
    mov rax, [str_used]
    mov r15, rax
    add r15, r13
    cmp r15, [str_arena_cap]
    jbe .fit
    mov rdi, r13
    call str_chunk_new
    mov r14, [str_arena_ptr]
    xor eax, eax
    mov [str_used], rax
    mov r15, r13
.fit:
    lea r10, [r14+rax]
    mov [r10], r12
    lea r8, [r10+8]
    mov rcx, r12
    mov r9, rbx
.cp:
    test rcx, rcx
    jz .cpdone
    mov al, [r9]
    mov [r8], al
    inc r9
    inc r8
    dec rcx
    jmp .cp
.cpdone:
    mov byte [r8], 0
    mov [str_used], r15
    mov rax, r10
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; str_chunk_new(rdi = нужный размер) -> mmap чанк (>= STRARENA), обнулить used
str_chunk_new:
    push rbx
    mov rbx, rdi
    cmp rbx, STRARENA
    jae .sz
    mov rbx, STRARENA
.sz:
    mov rax, SYS_MMAP
    xor rdi, rdi
    mov rsi, rbx
    mov rdx, 3                 ; PROT_READ|PROT_WRITE
    mov r10, 0x22              ; MAP_PRIVATE|MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    syscall
    test rax, rax
    js .fail
    mov [str_arena_ptr], rax
    mov [str_arena_cap], rbx
    mov qword [str_used], 0
    pop rbx
    ret
.fail:
    mov rdi, e_strfull
    mov rsi, e_strfull_len
    call die_lin

; =====================================================================
;  Классы символов
; =====================================================================
is_idstart:                   ; rdi = символ -> rax = 1/0
    xor eax, eax
    cmp dil, 'A'
    jb .cyr
    cmp dil, 'Z'
    jbe .yes
    cmp dil, '_'
    je .yes
    cmp dil, 'a'
    jb .cyr
    cmp dil, 'z'
    jbe .yes
.cyr:
    ; кириллица в UTF-8: ведущие байты U+0400..U+04FF (D0/D1)
    cmp dil, 0xD0
    je .yes
    cmp dil, 0xD1
    je .yes
    ret
.yes:
    mov eax, 1
    ret

is_idchar:                    ; rdi = символ -> rax = 1/0
    cmp dil, '0'
    jb .cont
    cmp dil, '9'
    jbe .yes
.cont:
    ; продолжение UTF-8 (80..BF) допустимо только внутри имени
    cmp dil, 0x80
    jb .start
    cmp dil, 0xBF
    jbe .yes
.start:
    jmp is_idstart
.yes:
    mov eax, 1
    ret

; =====================================================================
;  name_eq(rdi=ptr1, rsi=len1, rdx=ptr2, rcx=len2) -> rax = 1/0
;  Портит только rax, r8, r9. rdi/rsi/rdx/rcx не меняет!
; =====================================================================
name_eq:
    cmp rsi, rcx
    jne .no
    xor r8, r8
.loop:
    cmp r8, rcx
    jge .yes
    movzx eax, byte [rdi + r8]
    movzx r9d, byte [rdx + r8]
    cmp eax, r9d
    jne .no
    inc r8
    jmp .loop
.yes:
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret

; =====================================================================
;  Стек значений: {tag, val} по 16 байт
; =====================================================================
push_tv:                      ; rdi = tag, rsi = val
    mov rax, [valsp]
    cmp rax, MAXOSTK
    jge .over
    lea r10, [ostack]
    lea r8, [rax+rax]
    mov [r10 + r8*8], rdi
    mov [r10 + r8*8 + 8], rsi
    inc qword [valsp]
    ret
.over:
    mov rdi, e_ostk
    mov rsi, e_ostk_len
    call die_lin

push_num:                     ; xmm0 = число
    movq rsi, xmm0
    mov rdi, TAG_NUM
    jmp push_tv

push_mat:                     ; rdi = указатель на матрицу
    mov rsi, rdi
    mov rdi, TAG_MAT
    jmp push_tv

push_str:                     ; rdi = указатель на строку {len, bytes...}
    mov rsi, rdi
    mov rdi, TAG_STR
    jmp push_tv

pop_val:                      ; -> rax = tag, rdx = val, xmm0 = val
    mov rax, [valsp]
    test rax, rax
    jz .under
    dec rax
    mov [valsp], rax
    lea r10, [ostack]
    lea r8, [rax+rax]
    mov rdx, [r10 + r8*8 + 8]
    movq xmm0, rdx
    mov rax, [r10 + r8*8]
    ret
.under:
    mov rdi, e_ostk
    mov rsi, e_ostk_len
    call die_lin

pop_num:                      ; -> xmm0 = число (иначе ошибка)
    call pop_val
    cmp rax, TAG_NUM
    jne .bad
    ret
.bad:
    mov rdi, e_wantnum
    mov rsi, e_wantnum_len
    call die_lin

pop_mat:                      ; -> rdi = указатель на матрицу
    call pop_val
    cmp rax, TAG_MAT
    jne .bad
    mov rdi, rdx
    ret
.bad:
    mov rdi, e_wantmat
    mov rsi, e_wantmat_len
    call die_lin

; =====================================================================
;  Переменные: {nameptr, namelen, tag, val} по 32 байта
; =====================================================================
var_find:                     ; rdi=ptr, rsi=len -> rax = индекс | -1
    xor r8, r8
.loop:
    cmp r8, [nvars]
    jge .none
    mov rdx, r8
    add rdx, rdx
    add rdx, rdx
    lea r9, [vars]
    mov rcx, [r9 + rdx*8 + 8]   ; namelen
    cmp rcx, rsi
    jne .next
    mov rax, [r9 + rdx*8 + 0]   ; nameptr
    xor r10d, r10d
.b:
    cmp r10, rsi
    jge .found
    movzx r11d, byte [rax + r10]
    movzx ecx, byte [rdi + r10]
    cmp r11d, ecx
    jne .next
    inc r10
    jmp .b
.found:
    mov rax, r8
    ret
.next:
    inc r8
    jmp .loop
.none:
    mov rax, -1
    ret

var_set:                      ; rdi=ptr, rsi=len, rax=tag, rdx=val
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rax               ; tag
    mov r12, rdx               ; val
    mov r13, rdi               ; ptr
    mov r14, rsi               ; len
    call var_find
    cmp rax, -1
    jne .found
    mov rax, [nvars]
    cmp rax, MAXVAR
    jge .over
    inc qword [nvars]
.found:
    mov rdx, rax
    add rdx, rdx
    add rdx, rdx
    lea r9, [vars]
    mov [r9 + rdx*8 + 0], r13
    mov [r9 + rdx*8 + 8], r14
    mov [r9 + rdx*8 + 16], rbx
    mov [r9 + rdx*8 + 24], r12
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.over:
    mov rdi, e_manyvar
    mov rsi, e_manyvar_len
    call die_lin

; =====================================================================
;  Парсер выражений (рекурсивный спуск, результаты на стеке значений)
;  Грамматика:
;   выр  := слаг (опсравнение слаг)?
;   слаг := множ (( '+' | '-' ) множ)*
;   множ := унар (( '*' | '/' | '%' ) унар)*
;   унар := '-' унар | первичное
;   первичное := число | имя | имя '(' арги ')' | '(' выр ')'
; =====================================================================

eval_expr:
    jmp parse_cmp

; --- сравнения ---
parse_cmp:
    call parse_add
.l:
    call tok_cur
    cmp qword [rax], T_OP
    jne .done
    mov rcx, [rax+24]
    cmp rcx, OP_EQ
    je .bin
    cmp rcx, OP_NE
    je .bin
    cmp rcx, OP_LT
    je .bin
    cmp rcx, OP_LE
    je .bin
    cmp rcx, OP_GT
    je .bin
    cmp rcx, OP_GE
    je .bin
    jmp .done
.bin:
    push rcx                   ; код операции; вложенный разбор правого операнда
    inc qword [tokpos]         ; портит общие ячейки — держим код на стеке
    call parse_add
    call pop_num             ; b
    movsd xmm1, xmm0
    call pop_num             ; a
    pop rcx
    cmp rcx, OP_EQ
    je .eq
    cmp rcx, OP_NE
    je .ne
    cmp rcx, OP_LT
    je .lt
    cmp rcx, OP_LE
    je .le
    cmp rcx, OP_GT
    je .gt
    ; GE
    ucomisd xmm0, xmm1
    setae al
    jmp .res
.eq:
    ucomisd xmm0, xmm1
    sete al
    jmp .res
.ne:
    ucomisd xmm0, xmm1
    setne al
    jmp .res
.lt:
    ucomisd xmm0, xmm1
    setb al
    jmp .res
.le:
    ucomisd xmm0, xmm1
    setbe al
    jmp .res
.gt:
    ucomisd xmm0, xmm1
    seta al
    jmp .res
.res:
    movzx eax, al
    cvtsi2sd xmm0, eax
    call push_num
    jmp .l
.done:
    ret

; --- сложение и вычитание ---
parse_add:
    call parse_mul
.l:
    call tok_cur
    cmp qword [rax], T_OP
    jne .done
    mov rcx, [rax+24]
    cmp rcx, OP_PLUS
    je .bin
    cmp rcx, OP_MINUS
    je .bin
    jmp .done
.bin:
    push rcx                   ; код операции — на стек (см. parse_cmp)
    inc qword [tokpos]
    call parse_mul
    call pop_num             ; b
    movsd xmm1, xmm0
    call pop_num             ; a
    pop rcx
    cmp rcx, OP_PLUS
    je .plus
    subsd xmm0, xmm1
    jmp .push
.plus:
    addsd xmm0, xmm1
.push:
    call push_num
    jmp .l
.done:
    ret

; --- умножение, деление, остаток ---
parse_mul:
    call parse_unary
.l:
    call tok_cur
    cmp qword [rax], T_OP
    jne .done
    mov rcx, [rax+24]
    cmp rcx, OP_STAR
    je .bin
    cmp rcx, OP_SLASH
    je .bin
    cmp rcx, OP_MOD
    je .bin
    jmp .done
.bin:
    push rcx                   ; код операции — на стек (см. parse_cmp)
    inc qword [tokpos]
    call parse_unary
    call pop_num             ; b
    movsd xmm1, xmm0
    call pop_num             ; a
    pop rcx
    cmp rcx, OP_STAR
    je .mul
    cmp rcx, OP_SLASH
    je .div
    ; остаток: a - trunc(a/b)*b
    movsd xmm2, xmm0
    divsd xmm2, xmm1
    cvttsd2si rax, xmm2
    cvtsi2sd xmm3, rax
    mulsd xmm3, xmm1
    subsd xmm0, xmm3
    jmp .push
.mul:
    mulsd xmm0, xmm1
    jmp .push
.div:
    divsd xmm0, xmm1
.push:
    call push_num
    jmp .l
.done:
    ret

; --- унарный минус ---
parse_unary:
    call tok_cur
    cmp qword [rax], T_OP
    jne .prim
    cmp qword [rax+24], OP_MINUS
    jne .prim
    inc qword [tokpos]
    call parse_unary
    call pop_num
    movq rdx, xmm0
    mov rax, 0x8000000000000000
    xor rdx, rax
    movq xmm0, rdx
    call push_num
    ret
.prim:
    jmp parse_primary

; --- первичное ---
parse_primary:
    call tok_cur
    mov rcx, [rax]
    cmp rcx, T_NUM
    je .num
    cmp rcx, T_ID
    je .id
    cmp rcx, T_STR
    je .strbad
    cmp rcx, T_OP
    jne .badexpr
    cmp qword [rax+24], OP_LP
    jne .badexpr
    ; '(' выр ')'
    inc qword [tokpos]
    call parse_cmp
    call tok_cur
    cmp qword [rax], T_OP
    jne .badrp
    cmp qword [rax+24], OP_RP
    jne .badrp
    inc qword [tokpos]
    ret
.num:
    movq xmm0, [rax+24]
    inc qword [tokpos]
    call push_num
    ret
.id:
    mov rdx, [rax+8]
    mov [p_id_ptr], rdx
    mov rdx, [rax+16]
    mov [p_id_len], rdx
    ; за именем скобка? -> вызов встроенной функции
    call tok_peek
    cmp qword [rax], T_OP
    jne .var
    cmp qword [rax+24], OP_LP
    jne .var
    ; разбор аргументов; имя вызова — на аппаратный стек:
    ; аргументы (parse_primary для X, Y, ...) затирают p_id_ptr
    push qword [p_id_ptr]
    push qword [p_id_len]
    add qword [tokpos], 2     ; пропустить имя и '('
    mov qword [call_argc], 0
    call tok_cur
    cmp qword [rax], T_OP
    jne .argloop
    cmp qword [rax+24], OP_RP
    je .rp                    ; через .rp — съесть ')', затем .callnow
.argloop:
    mov rax, [call_argc]
    push rax                  ; частичный счётчик внешнего вызова: вложенные
    call parse_cmp            ; вызовы (f(g(...))) обнуляют call_argc
    pop rax
    inc rax
    mov [call_argc], rax      ; внешний счётчик: +1 аргумент
    call tok_cur
    cmp qword [rax], T_OP
    jne .badcr
    mov rcx, [rax+24]
    cmp rcx, OP_COMMA
    je .comma
    cmp rcx, OP_RP
    je .rp
    jmp .badcr
.comma:
    inc qword [tokpos]
    jmp .argloop
.rp:
    inc qword [tokpos]
.callnow:
    pop rsi                   ; длина имени вызова
    pop rdi                   ; указатель имени вызова
    mov rdx, [call_argc]
    ; пользовательская функция имеет приоритет над встроенной
    push rdi
    push rsi
    push rdx
    call func_find
    pop rdx
    pop rsi
    pop rdi
    cmp rax, -1
    je .builtin
    mov rdi, rax
    mov rsi, rdx
    call call_user
    ret
.builtin:
    call call_builtin
    ret
.var:
    inc qword [tokpos]
    mov rdi, [p_id_ptr]
    mov rsi, [p_id_len]
    call var_find
    cmp rax, -1
    je .unkvar
    mov rdx, rax
    add rdx, rdx
    add rdx, rdx
    lea r9, [vars]
    mov rdi, [r9 + rdx*8 + 16]
    mov rsi, [r9 + rdx*8 + 24]
    call push_tv
    ret
.strbad:
    ; строковый литерал как значение
    mov rdi, [rax+8]
    mov rsi, [rax+16]
    inc qword [tokpos]
    call str_new
    mov rdi, TAG_STR
    mov rsi, rax
    call push_tv
    ret
.badexpr:
    mov rdi, e_expr
    mov rsi, e_expr_len
    call die_lin
.badrp:
    mov rdi, e_rparen
    mov rsi, e_rparen_len
    call die_lin
.badcr:
    mov rdi, e_commarp
    mov rsi, e_commarp_len
    call die_lin
.unkvar:
    mov rdi, e_unkvar
    mov rsi, e_unkvar_len
    call die_lin
; =====================================================================
;  ЧАСТЬ 4: встроенные функции neiro (матрицы, числа, время)
;  Аргументы снимаются со стека значений в обратном порядке.
; =====================================================================

%macro ARITY 1                ; ровно %1 аргументов, иначе ошибка
    cmp qword [cb_argc], %1
    jne %%bad
    jmp %%ok
%%bad:
    mov rdi, e_args
    mov rsi, e_args_len
    call die_lin
%%ok:
%endmacro

; ---------------------------------------------------------------------
;  NEIRO-азбука (NAZ)
;  Внутренний алфавит из 63 символов, допустимых в именах neiro.
;  Код буквы — два байта: 'n' + символ naz_alpha[индекс].
;  Индексы:
;    0..25  — английские строчные a..z
;    26..58 — русские строчные а..я (ё после е)
;    59     — маркер заглавной буквы (далее идёт код буквы)
;    60     — пробел, 61 — точка, 62 — запятая
; ---------------------------------------------------------------------
section .rodata
naz_alpha: db "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_"
naz_alpha_len equ $-naz_alpha
; маркер формата NAZ: без него unneiro() отказывается декодировать
naz_marker: db "_NAZ1_"
naz_marker_len equ $-naz_marker

; алфавиты как данные языка (строчные + заглавные)
abc_ru: db "абвгдеёжзийклмнопрстуфхцчшщъыьэюяАБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ"
abc_ru_len equ $-abc_ru
abc_en: db "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
abc_en_len equ $-abc_en

; --- v0.7 long-context: GPU-matmul (opt-in daemon F4.3) ---
gpu_path_a:    db "/tmp/neiro_gpumatmul_A.nrw"
gpu_path_a_len equ $-gpu_path_a
gpu_path_b:    db "/tmp/neiro_gpumatmul_B.nrw"
gpu_path_b_len equ $-gpu_path_b
gpu_path_c:    db "/tmp/neiro_gpumatmul_C.nrw"
gpu_path_c_len equ $-gpu_path_c
gpu_cmd:       db "tochka_sborki/gpu_matmul_client /tmp/neiro_gpumatmul_A.nrw /tmp/neiro_gpumatmul_B.nrw /tmp/neiro_gpumatmul_C.nrw 127.0.0.1 ${NEIRO_GPU_PORT:-19777}"
gpu_cmd_len    equ $-gpu_cmd
e_gpufail:     db "gpumatmul: gpu-daemon/client недоступен (make gpu-daemon gpu-client)"
e_gpufail_len  equ $-e_gpufail

ru_lo: db 0xD0,0xB0, 0xD0,0xB1, 0xD0,0xB2, 0xD0,0xB3, 0xD0,0xB4, 0xD0,0xB5
       db 0xD1,0x91, 0xD0,0xB6, 0xD0,0xB7, 0xD0,0xB8, 0xD0,0xB9, 0xD0,0xBA
       db 0xD0,0xBB, 0xD0,0xBC, 0xD0,0xBD, 0xD0,0xBE, 0xD0,0xBF, 0xD1,0x80
       db 0xD1,0x81, 0xD1,0x82, 0xD1,0x83, 0xD1,0x84, 0xD1,0x85, 0xD1,0x86
       db 0xD1,0x87, 0xD1,0x88, 0xD1,0x89, 0xD1,0x8A, 0xD1,0x8B, 0xD1,0x8C
       db 0xD1,0x8D, 0xD1,0x8E, 0xD1,0x8F

ru_up: db 0xD0,0x90, 0xD0,0x91, 0xD0,0x92, 0xD0,0x93, 0xD0,0x94, 0xD0,0x95
       db 0xD0,0x81, 0xD0,0x96, 0xD0,0x97, 0xD0,0x98, 0xD0,0x99, 0xD0,0x9A
       db 0xD0,0x9B, 0xD0,0x9C, 0xD0,0x9D, 0xD0,0x9E, 0xD0,0x9F, 0xD0,0xA0
       db 0xD0,0xA1, 0xD0,0xA2, 0xD0,0xA3, 0xD0,0xA4, 0xD0,0xA5, 0xD0,0xA6
       db 0xD0,0xA7, 0xD0,0xA8, 0xD0,0xA9, 0xD0,0xAA, 0xD0,0xAB, 0xD0,0xAC
       db 0xD0,0xAD, 0xD0,0xAE, 0xD0,0xAF

section .text

; =====================================================================
;  call_builtin(rdi = имя, rsi = длина, rdx = argc) — диспетчер
; =====================================================================
call_builtin:
    mov [cb_nameptr], rdi
    mov [cb_namelen], rsi
    mov [cb_argc], rdx
    mov rdx, bn_rand
    mov rcx, bn_rand_len
    call name_eq
    test rax, rax
    jnz b_rand
    mov rdx, bn_time
    mov rcx, bn_time_len
    call name_eq
    test rax, rax
    jnz b_time
    mov rdx, bn_random
    mov rcx, bn_random_len
    call name_eq
    test rax, rax
    jnz b_random
    mov rdx, bn_zeros
    mov rcx, bn_zeros_len
    call name_eq
    test rax, rax
    jnz b_zeros
    mov rdx, bn_ones
    mov rcx, bn_ones_len
    call name_eq
    test rax, rax
    jnz b_ones
    mov rdx, bn_mat
    mov rcx, bn_mat_len
    call name_eq
    test rax, rax
    jnz b_mat
    mov rdx, bn_matmul
    mov rcx, bn_matmul_len
    call name_eq
    test rax, rax
    jnz b_matmul
    mov rdx, bn_addm
    mov rcx, bn_addm_len
    call name_eq
    test rax, rax
    jnz b_addm
    mov rdx, bn_subm
    mov rcx, bn_subm_len
    call name_eq
    test rax, rax
    jnz b_subm
    mov rdx, bn_mulm
    mov rcx, bn_mulm_len
    call name_eq
    test rax, rax
    jnz b_mulm
    mov rdx, bn_scalem
    mov rcx, bn_scalem_len
    call name_eq
    test rax, rax
    jnz b_scalem
    mov rdx, bn_tanhm
    mov rcx, bn_tanhm_len
    call name_eq
    test rax, rax
    jnz b_tanhm
    mov rdx, bn_dtanhm
    mov rcx, bn_dtanhm_len
    call name_eq
    test rax, rax
    jnz b_dtanhm
    mov rdx, bn_abs
    mov rcx, bn_abs_len
    call name_eq
    test rax, rax
    jnz b_abs
    mov rdx, bn_sqrt
    mov rcx, bn_sqrt_len
    call name_eq
    test rax, rax
    jnz b_sqrt
    mov rdx, bn_log
    mov rcx, bn_log_len
    call name_eq
    test rax, rax
    jnz b_log
    mov rdx, bn_log_ru
    mov rcx, bn_log_ru_len
    call name_eq
    test rax, rax
    jnz b_log
    mov rdx, bn_floor
    mov rcx, bn_floor_len
    call name_eq
    test rax, rax
    jnz b_floor
    mov rdx, bn_ceil
    mov rcx, bn_ceil_len
    call name_eq
    test rax, rax
    jnz b_ceil
    mov rdx, bn_min
    mov rcx, bn_min_len
    call name_eq
    test rax, rax
    jnz b_min
    mov rdx, bn_max
    mov rcx, bn_max_len
    call name_eq
    test rax, rax
    jnz b_max
    mov rdx, bn_relu
    mov rcx, bn_relu_len
    call name_eq
    test rax, rax
    jnz b_relu
    mov rdx, bn_sigmoid
    mov rcx, bn_sigmoid_len
    call name_eq
    test rax, rax
    jnz b_sigmoid
    mov rdx, bn_argmax
    mov rcx, bn_argmax_len
    call name_eq
    test rax, rax
    jnz b_argmax
    mov rdx, bn_argmax_ru
    mov rcx, bn_argmax_ru_len
    call name_eq
    test rax, rax
    jnz b_argmax
    mov rdx, bn_argmaxrow
    mov rcx, bn_argmaxrow_len
    call name_eq
    test rax, rax
    jnz b_argmaxrow
    mov rdx, bn_codepoints
    mov rcx, bn_codepoints_len
    call name_eq
    test rax, rax
    jnz b_codepoints
    mov rdx, bn_tanh
    mov rcx, bn_tanh_len
    call name_eq
    test rax, rax
    jnz b_tanh
    mov rdx, bn_exp
    mov rcx, bn_exp_len
    call name_eq
    test rax, rax
    jnz b_exp
    mov rdx, bn_transpose
    mov rcx, bn_transpose_len
    call name_eq
    test rax, rax
    jnz b_transpose
    mov rdx, bn_rowslice
    mov rcx, bn_rowslice_len
    call name_eq
    test rax, rax
    jnz b_rowslice
    mov rdx, bn_mean
    mov rcx, bn_mean_len
    call name_eq
    test rax, rax
    jnz b_mean
    mov rdx, bn_rows
    mov rcx, bn_rows_len
    call name_eq
    test rax, rax
    jnz b_rows
    mov rdx, bn_cols
    mov rcx, bn_cols_len
    call name_eq
    test rax, rax
    jnz b_cols
    mov rdx, bn_at
    mov rcx, bn_at_len
    call name_eq
    test rax, rax
    jnz b_at
    mov rdx, bn_setat
    mov rcx, bn_setat_len
    call name_eq
    test rax, rax
    jnz b_setat
    mov rdx, bn_colsum
    mov rcx, bn_colsum_len
    call name_eq
    test rax, rax
    jnz b_colsum
    mov rdx, bn_rowsum
    mov rcx, bn_rowsum_len
    call name_eq
    test rax, rax
    jnz b_rowsum
    mov rdx, bn_save
    mov rcx, bn_save_len
    call name_eq
    test rax, rax
    jnz b_save
    mov rdx, bn_load
    mov rcx, bn_load_len
    call name_eq
    test rax, rax
    jnz b_load
    mov rdx, bn_exec
    mov rcx, bn_exec_len
    call name_eq
    test rax, rax
    jnz b_exec
    mov rdx, bn_seed
    mov rcx, bn_seed_len
    call name_eq
    test rax, rax
    jnz b_seed
    mov rdx, bn_readfile
    mov rcx, bn_readfile_len
    call name_eq
    test rax, rax
    jnz b_readfile
    mov rdx, bn_fopen
    mov rcx, bn_fopen_len
    call name_eq
    test rax, rax
    jnz b_fopen
    mov rdx, bn_fputs
    mov rcx, bn_fputs_len
    call name_eq
    test rax, rax
    jnz b_fputs
    mov rdx, bn_fputc
    mov rcx, bn_fputc_len
    call name_eq
    test rax, rax
    jnz b_fputc
    mov rdx, bn_fputi
    mov rcx, bn_fputi_len
    call name_eq
    test rax, rax
    jnz b_fputi
    mov rdx, bn_fputf
    mov rcx, bn_fputf_len
    call name_eq
    test rax, rax
    jnz b_fputf
    mov rdx, bn_fclose
    mov rcx, bn_fclose_len
    call name_eq
    test rax, rax
    jnz b_fclose
    mov rdx, bn_argc
    mov rcx, bn_argc_len
    call name_eq
    test rax, rax
    jnz b_argc
    mov rdx, bn_env
    mov rcx, bn_env_len
    call name_eq
    test rax, rax
    jnz b_env
    mov rdx, bn_exit
    mov rcx, bn_exit_len
    call name_eq
    test rax, rax
    jnz b_exit
    mov rdx, bn_gcd
    mov rcx, bn_gcd_len
    call name_eq
    test rax, rax
    jnz b_gcd
    mov rdx, bn_pow
    mov rcx, bn_pow_len
    call name_eq
    test rax, rax
    jnz b_pow
    mov rdx, bn_round
    mov rcx, bn_round_len
    call name_eq
    test rax, rax
    jnz b_round
    mov rdx, bn_arg
    mov rcx, bn_arg_len
    call name_eq
    test rax, rax
    jnz b_arg
    mov rdx, bn_slen
    mov rcx, bn_slen_len
    call name_eq
    test rax, rax
    jnz b_slen
    mov rdx, bn_schr
    mov rcx, bn_schr_len
    call name_eq
    test rax, rax
    jnz b_schr
    mov rdx, bn_blen
    mov rcx, bn_blen_len
    call name_eq
    test rax, rax
    jnz b_blen
    mov rdx, bn_bchr
    mov rcx, bn_bchr_len
    call name_eq
    test rax, rax
    jnz b_bchr
    mov rdx, bn_strcat
    mov rcx, bn_strcat_len
    call name_eq
    test rax, rax
    jnz b_strcat
    mov rdx, bn_strcat_ru
    mov rcx, bn_strcat_ru_len
    call name_eq
    test rax, rax
    jnz b_strcat
    mov rdx, bn_substr
    mov rcx, bn_substr_len
    call name_eq
    test rax, rax
    jnz b_substr
    mov rdx, bn_substr_ru
    mov rcx, bn_substr_ru_len
    call name_eq
    test rax, rax
    jnz b_substr
    mov rdx, bn_strfind
    mov rcx, bn_strfind_len
    call name_eq
    test rax, rax
    jnz b_strfind
    mov rdx, bn_strfind_ru
    mov rcx, bn_strfind_ru_len
    call name_eq
    test rax, rax
    jnz b_strfind
    mov rdx, bn_strcmp
    mov rcx, bn_strcmp_len
    call name_eq
    test rax, rax
    jnz b_strcmp
    mov rdx, bn_strcmp_ru
    mov rcx, bn_strcmp_ru_len
    call name_eq
    test rax, rax
    jnz b_strcmp
    mov rdx, bn_streq
    mov rcx, bn_streq_len
    call name_eq
    test rax, rax
    jnz b_streq
    mov rdx, bn_streq_ru
    mov rcx, bn_streq_ru_len
    call name_eq
    test rax, rax
    jnz b_streq
    ; --- v0.6: число/байт в текст ---
    mov rdx, bn_tostr
    mov rcx, bn_tostr_len
    call name_eq
    test rax, rax
    jnz b_tostr
    mov rdx, bn_tostr_ru
    mov rcx, bn_tostr_ru_len
    call name_eq
    test rax, rax
    jnz b_tostr
    mov rdx, bn_itos
    mov rcx, bn_itos_len
    call name_eq
    test rax, rax
    jnz b_itos
    mov rdx, bn_itos_ru
    mov rcx, bn_itos_ru_len
    call name_eq
    test rax, rax
    jnz b_itos
    mov rdx, bn_chr
    mov rcx, bn_chr_len
    call name_eq
    test rax, rax
    jnz b_chr
    mov rdx, bn_chr_ru
    mov rcx, bn_chr_ru_len
    call name_eq
    test rax, rax
    jnz b_chr
    ; --- v0.6: текст, числа, версия, язык ---
    mov rdx, bn_read_text
    mov rcx, bn_read_text_len
    call name_eq
    test rax, rax
    jnz b_read_text
    mov rdx, bn_read_text_ru
    mov rcx, bn_read_text_ru_len
    call name_eq
    test rax, rax
    jnz b_read_text
    mov rdx, bn_write_text
    mov rcx, bn_write_text_len
    call name_eq
    test rax, rax
    jnz b_write_text
    mov rdx, bn_write_text_ru
    mov rcx, bn_write_text_ru_len
    call name_eq
    test rax, rax
    jnz b_write_text
    mov rdx, bn_append_text
    mov rcx, bn_append_text_len
    call name_eq
    test rax, rax
    jnz b_append_text
    mov rdx, bn_append_text_ru
    mov rcx, bn_append_text_ru_len
    call name_eq
    test rax, rax
    jnz b_append_text
    mov rdx, bn_tonum
    mov rcx, bn_tonum_len
    call name_eq
    test rax, rax
    jnz b_tonum
    mov rdx, bn_tonum_ru
    mov rcx, bn_tonum_ru_len
    call name_eq
    test rax, rax
    jnz b_tonum
    mov rdx, bn_version
    mov rcx, bn_version_len
    call name_eq
    test rax, rax
    jnz b_version
    mov rdx, bn_version_ru
    mov rcx, bn_version_ru_len
    call name_eq
    test rax, rax
    jnz b_version
    mov rdx, bn_lang
    mov rcx, bn_lang_len
    call name_eq
    test rax, rax
    jnz b_lang
    mov rdx, bn_lang_ru
    mov rcx, bn_lang_ru_len
    call name_eq
    test rax, rax
    jnz b_lang
    mov rdx, bn_grad
    mov rcx, bn_grad_len
    call name_eq
    test rax, rax
    jnz b_grad
    mov rdx, bn_grad_ru
    mov rcx, bn_grad_ru_len
    call name_eq
    test rax, rax
    jnz b_grad
    mov rdx, bn_gradm
    mov rcx, bn_gradm_len
    call name_eq
    test rax, rax
    jnz b_gradm
    mov rdx, bn_gradm_ru
    mov rcx, bn_gradm_ru_len
    call name_eq
    test rax, rax
    jnz b_gradm
    mov rdx, bn_dns_a
    mov rcx, bn_dns_a_len
    call name_eq
    test rax, rax
    jnz b_dns_a
    mov rdx, bn_gc
    mov rcx, bn_gc_len
    call name_eq
    test rax, rax
    jnz b_gc
    mov rdx, bn_gc_ru
    mov rcx, bn_gc_ru_len
    call name_eq
    test rax, rax
    jnz b_gc
    mov rdx, bn_nazbuka
    mov rcx, bn_nazbuka_len
    call name_eq
    test rax, rax
    jnz b_nazbuka
    mov rdx, bn_neiro
    mov rcx, bn_neiro_len
    call name_eq
    test rax, rax
    jnz b_neiro
    mov rdx, bn_unneiro
    mov rcx, bn_unneiro_len
    call name_eq
    test rax, rax
    jnz b_unneiro
    mov rdx, bn_azbuka
    mov rcx, bn_azbuka_len
    call name_eq
    test rax, rax
    jnz b_nazbuka
    mov rdx, bn_neiro_ru
    mov rcx, bn_neiro_ru_len
    call name_eq
    test rax, rax
    jnz b_neiro
    mov rdx, bn_unneiro_ru
    mov rcx, bn_unneiro_ru_len
    call name_eq
    test rax, rax
    jnz b_unneiro
    mov rdx, bn_abc_ru
    mov rcx, bn_abc_ru_len
    call name_eq
    test rax, rax
    jnz b_abc_ru
    mov rdx, bn_abc_en
    mov rcx, bn_abc_en_len
    call name_eq
    test rax, rax
    jnz b_abc_en
    mov rdx, bn_abc_ru_ru
    mov rcx, bn_abc_ru_ru_len
    call name_eq
    test rax, rax
    jnz b_abc_ru
    mov rdx, bn_abc_en_ru
    mov rcx, bn_abc_en_ru_len
    call name_eq
    test rax, rax
    jnz b_abc_en
    ; --- v0.3: NAZ-исполнение ---
    mov rdx, bn_naz_run
    mov rcx, bn_naz_run_len
    call name_eq
    test rax, rax
    jnz b_naz_run
    mov rdx, bn_naz_run_ru
    mov rcx, bn_naz_run_ru_len
    call name_eq
    test rax, rax
    jnz b_naz_run
    mov rdx, bn_naz_exec
    mov rcx, bn_naz_exec_len
    call name_eq
    test rax, rax
    jnz b_naz_exec
    mov rdx, bn_naz_exec_ru
    mov rcx, bn_naz_exec_ru_len
    call name_eq
    test rax, rax
    jnz b_naz_exec
    ; --- v0.3: память / состояние ---
    mov rdx, bn_freem
    mov rcx, bn_freem_len
    call name_eq
    test rax, rax
    jnz b_freem
    mov rdx, bn_freem_ru
    mov rcx, bn_freem_ru_len
    call name_eq
    test rax, rax
    jnz b_freem
    mov rdx, bn_dump
    mov rcx, bn_dump_len
    call name_eq
    test rax, rax
    jnz b_dump
    mov rdx, bn_dump_ru
    mov rcx, bn_dump_ru_len
    call name_eq
    test rax, rax
    jnz b_dump
    mov rdx, bn_restore
    mov rcx, bn_restore_len
    call name_eq
    test rax, rax
    jnz b_restore
    mov rdx, bn_restore_ru
    mov rcx, bn_restore_ru_len
    call name_eq
    test rax, rax
    jnz b_restore
    ; --- v0.3: сеть ---
    mov rdx, bn_tcp_connect
    mov rcx, bn_tcp_connect_len
    call name_eq
    test rax, rax
    jnz b_tcp_connect
    mov rdx, bn_tcp_send
    mov rcx, bn_tcp_send_len
    call name_eq
    test rax, rax
    jnz b_tcp_send
    mov rdx, bn_tcp_recv
    mov rcx, bn_tcp_recv_len
    call name_eq
    test rax, rax
    jnz b_tcp_recv
    mov rdx, bn_tcp_close
    mov rcx, bn_tcp_close_len
    call name_eq
    test rax, rax
    jnz b_tcp_close
    mov rdx, bn_tcp_listen
    mov rcx, bn_tcp_listen_len
    call name_eq
    test rax, rax
    jnz b_tcp_listen
    mov rdx, bn_tcp_accept
    mov rcx, bn_tcp_accept_len
    call name_eq
    test rax, rax
    jnz b_tcp_accept
    mov rdx, bn_json_escape
    mov rcx, bn_json_escape_len
    call name_eq
    test rax, rax
    jnz b_json_escape
    mov rdx, bn_json_get
    mov rcx, bn_json_get_len
    call name_eq
    test rax, rax
    jnz b_json_get
    mov rdx, bn_http_post
    mov rcx, bn_http_post_len
    call name_eq
    test rax, rax
    jnz b_http_post
    ; --- v0.4 G2: reverse-mode autograd ---
    mov rdx, bn_tape_start
    mov rcx, bn_tape_start_len
    call name_eq
    test rax, rax
    jnz b_tape_start
    mov rdx, bn_tape_start_ru
    mov rcx, bn_tape_start_ru_len
    call name_eq
    test rax, rax
    jnz b_tape_start
    mov rdx, bn_tape_stop
    mov rcx, bn_tape_stop_len
    call name_eq
    test rax, rax
    jnz b_tape_stop
    mov rdx, bn_backward
    mov rcx, bn_backward_len
    call name_eq
    test rax, rax
    jnz b_backward
    mov rdx, bn_backward_ru
    mov rcx, bn_backward_ru_len
    call name_eq
    test rax, rax
    jnz b_backward
    mov rdx, bn_grad_of
    mov rcx, bn_grad_of_len
    call name_eq
    test rax, rax
    jnz b_grad_of
    mov rdx, bn_grad_of_ru
    mov rcx, bn_grad_of_ru_len
    call name_eq
    test rax, rax
    jnz b_grad_of
    mov rdx, bn_tape_len
    mov rcx, bn_tape_len_len
    call name_eq
    test rax, rax
    jnz b_tape_len
    mov rdx, bn_tape_len_ru
    mov rcx, bn_tape_len_ru_len
    call name_eq
    test rax, rax
    jnz b_tape_len
    ; --- v0.4 G3: операции для реальных сетей ---
    mov rdx, bn_sum
    mov rcx, bn_sum_len
    call name_eq
    test rax, rax
    jnz b_sum
    mov rdx, bn_sum_ru
    mov rcx, bn_sum_ru_len
    call name_eq
    test rax, rax
    jnz b_sum
    mov rdx, bn_attn_tiled
    mov rcx, bn_attn_tiled_len
    call name_eq
    test rax, rax
    jnz b_attn_tiled
    mov rdx, bn_attn_causal_tiled
    mov rcx, bn_attn_causal_tiled_len
    call name_eq
    test rax, rax
    jnz b_attn_causal_tiled
    mov rdx, bn_attn
    mov rcx, bn_attn_len
    call name_eq
    test rax, rax
    jnz b_attn
    mov rdx, bn_matcap
    mov rcx, bn_matcap_len
    call name_eq
    test rax, rax
    jnz b_matcap
    mov rdx, bn_gpumatmul
    mov rcx, bn_gpumatmul_len
    call name_eq
    test rax, rax
    jnz b_gpumatmul
    mov rdx, bn_softmax
    mov rcx, bn_softmax_len
    call name_eq
    test rax, rax
    jnz b_softmax
    mov rdx, bn_softmax_ru
    mov rcx, bn_softmax_ru_len
    call name_eq
    test rax, rax
    jnz b_softmax
    mov rdx, bn_crossentropy
    mov rcx, bn_crossentropy_len
    call name_eq
    test rax, rax
    jnz b_crossentropy
    mov rdx, bn_crossentropy_ru
    mov rcx, bn_crossentropy_ru_len
    call name_eq
    test rax, rax
    jnz b_crossentropy
    mov rdx, bn_mce
    mov rcx, bn_mce_len
    call name_eq
    test rax, rax
    jnz b_masked_crossentropy
    ; --- v0.5 R0: ресурсы машины ---
    mov rdx, bn_ncpu
    mov rcx, bn_ncpu_len
    call name_eq
    test rax, rax
    jnz b_ncpu
    mov rdx, bn_ncpu_ru
    mov rcx, bn_ncpu_ru_len
    call name_eq
    test rax, rax
    jnz b_ncpu
    mov rdx, bn_cpuinfo
    mov rcx, bn_cpuinfo_len
    call name_eq
    test rax, rax
    jnz b_cpuinfo
    mov rdx, bn_cpuinfo_ru
    mov rcx, bn_cpuinfo_ru_len
    call name_eq
    test rax, rax
    jnz b_cpuinfo
    mov rdi, e_unkfn
    mov rsi, e_unkfn_len
    call die_lin

; =====================================================================
;  mkmatrix(rdi = rows, rsi = cols) -> rax = матрица
;  Память: {rows:u64, cols:u64, data...}, mmap (обнулена)
; =====================================================================
mkmatrix:
    push rbx
    push r12
    mov rbx, rdi               ; rows
    mov r12, rsi               ; cols
    test rbx, rbx
    js .bad
    test r12, r12
    js .bad
    mov rax, rbx
    imul rax, r12
    ; MAXMATELEM=2^32 не влезает в imm32 знакорасширенный cmp r64,imm32 —
    ; грузим в регистр, иначе NASM обрезает константу до 0 и отвергает любую матрицу.
    mov rcx, MAXMATELEM
    cmp rax, rcx
    ja .bad
    ; --- v0.3 GC: переиспользовать освобождённый блок с тем же числом элементов ---
    mov rdi, rbx
    mov rsi, r12
    call mat_try_reuse
    test rax, rax
    jz .pool_miss
    inc qword [pool_hits]
    mov rdi, rax
    call mat_reg
    pop r12
    pop rbx
    ret
.pool_miss:
    inc qword [pool_misses]
.alloc:
    mov rax, rbx
    imul rax, r12
    shl rax, 3
    add rax, 16                ; длина блока
    mov r10, 0x22              ; MAP_PRIVATE | MAP_ANONYMOUS
    mov rdx, 3                 ; PROT_READ | PROT_WRITE
    mov r8, -1
    xor r9d, r9d
    mov rsi, rax               ; len
    xor edi, edi               ; addr = NULL
    mov rax, SYS_MMAP
    syscall
    test rax, rax
    js .mmapfail
    mov [rax], rbx             ; rows
    mov [rax+8], r12           ; cols
    mov rdi, rax
    call mat_reg
    pop r12
    pop rbx
    ret
.bad:
    mov rdi, e_bigmat
    mov rsi, e_bigmat_len
    call die_lin
.mmapfail:
    mov rdi, e_mmap
    mov rsi, e_mmap_len
    call die_lin

; =====================================================================
;  mat_try_reuse(rdi = rows, rsi = cols) -> rax = блок | 0
;  Ключ пула — число элементов rows*cols, не форма. Найденный блок
;  получает новую форму в заголовке, данные обнуляются.
; =====================================================================
mat_try_reuse:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi               ; rows
    mov r13, rsi               ; cols
    mov rax, rdi
    imul rax, rsi              ; элементов
    mov r14, rax
    mov r15, [mfree_n]
    xor ebx, ebx
.search:
    cmp rbx, r15
    jge .none
    lea r10, [mfree]
    mov rdx, [r10 + rbx*8]
    test rdx, rdx
    jz .next
    mov rax, [rdx]
    imul rax, [rdx+8]
    cmp rax, r14
    je .found
.next:
    inc rbx
    jmp .search
.found:
    ; удалить запись rbx: на её место — последняя
    lea r10, [mfree]
    mov rdx, [r10 + rbx*8]
    dec r15
    mov [mfree_n], r15
    mov rax, [r10 + r15*8]
    mov [r10 + rbx*8], rax
    ; обнулить и заполнить заголовок
    mov [rdx], r12
    mov [rdx+8], r13
    lea rdi, [rdx+16]
    mov rcx, r14
    xor eax, eax
    rep stosq
    mov rax, rdx
    jmp .done
.none:
    xor eax, eax
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  freem(m) / освободить(m) — вернуть матрицу в арену переиспользования
; =====================================================================
b_freem:
    ARITY 1
    call pop_val
    cmp rax, TAG_MAT
    jne .needmat
    test rdx, rdx
    jz .ok
    mov rax, [mfree_n]
    cmp rax, 4096
    jge .ok                    ; список полон — блок просто остаётся mmap
    lea r10, [mfree]
    mov [r10 + rax*8], rdx
    inc qword [mfree_n]
    mov rdi, rdx
    call mat_unreg
.ok:
    movsd xmm0, [c_1]
    call push_num
    ret
.needmat:
    mov rdi, e_wantmat
    mov rsi, e_wantmat_len
    call die_lin

; =====================================================================
;  rand(k?) — случайное число
; =====================================================================
b_rand:
    cmp qword [cb_argc], 1
    je .k
    call urand
    jmp .push
.k:
    call pop_num               ; k
    movsd [rand_k], xmm0       ; k в память: urand портит xmm0-7
    call urand
    mulsd xmm0, [rand_k]
.push:
    call push_num
    ret

; =====================================================================
;  time() — секунды с эпохи (для замеров скорости)
; =====================================================================
b_time:
    mov rax, SYS_CLOCK
    xor edi, edi
    mov rsi, tspec
    syscall
    test rax, rax
    js .fail
    cvtsi2sd xmm0, [tspec]
    cvtsi2sd xmm1, [tspec+8]
    movsd xmm2, [c_1e9]
    divsd xmm1, xmm2
    addsd xmm0, xmm1
    call push_num
    ret
.fail:
    xorps xmm0, xmm0
    call push_num
    ret

; =====================================================================
;  random(r, c, k) — матрица со значениями из [-k, k]
; =====================================================================
b_random:
    ARITY 3
    push rbx
    push r12
    push r13
    call pop_num               ; k
    movsd [rand_k], xmm0       ; k в память: urand портит xmm0-7
    call pop_num               ; c
    cvttsd2si rsi, xmm0
    call pop_num               ; r
    cvttsd2si rdi, xmm0
    call mkmatrix
    mov rbx, rax
    mov r12, [rbx]
    imul r12, [rbx+8]          ; счётчик в callee-saved: urand портит rdx/rcx
    lea r13, [rbx+16]          ; указатель данных в callee-saved
.fill:
    test r12, r12
    jz .done
    call urand
    addsd xmm0, xmm0           ; [0,2)
    subsd xmm0, [c_1]          ; [-1,1)
    mulsd xmm0, [rand_k]       ; [-k,k)
    movsd [r13], xmm0
    add r13, 8
    dec r12
    jmp .fill
.done:
    mov rdi, rbx
    call push_mat
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  zeros(r, c) — нулевая матрица (mmap уже обнулён)
; =====================================================================
b_zeros:
    ARITY 2
    push rbx
    call pop_num               ; c
    cvttsd2si rsi, xmm0
    call pop_num               ; r
    cvttsd2si rdi, xmm0
    call mkmatrix
    mov rdi, rax
    call push_mat
    pop rbx
    ret

; =====================================================================
;  ones(r, c) — матрица из единиц
; =====================================================================
b_ones:
    ARITY 2
    push rbx
    push r12
    call pop_num               ; c
    cvttsd2si rsi, xmm0
    call pop_num               ; r
    cvttsd2si rdi, xmm0
    call mkmatrix
    mov rbx, rax
    mov rcx, [rbx]
    imul rcx, [rbx+8]
    lea rdx, [rbx+16]
.fill:
    test rcx, rcx
    jz .done
    movsd xmm0, [c_1]
    movsd [rdx], xmm0
    add rdx, 8
    dec rcx
    jmp .fill
.done:
    mov rdi, rbx
    call push_mat
    pop r12
    pop rbx
    ret

; =====================================================================
;  mat(r, c, v...) — литерал матрицы (значения по строкам)
; =====================================================================
b_mat:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r15, [cb_argc]
    cmp r15, 2
    jb .badargs
    sub r15, 2                 ; сколько задано значений
    cmp r15, 256
    ja .toomany
    ; снять значения (в обратном порядке) в mat_args
    xor r13d, r13d
.popvals:
    cmp r13, r15
    jge .vals_done
    call pop_num
    movq rax, xmm0
    mov [mat_args + r13*8], rax
    inc r13
    jmp .popvals
.vals_done:
    call pop_num               ; c
    cvttsd2si r12, xmm0
    call pop_num               ; r
    cvttsd2si rax, xmm0
    mov rdi, rax
    mov rsi, r12
    call mkmatrix
    mov rbx, rax
    mov rcx, [rbx]
    imul rcx, [rbx+8]          ; всего элементов
    ; data[k] = mat_args[nvals-1-k] для k < min(nvals, всего)
    xor r8d, r8d
.fill:
    cmp r8, r15
    jge .done
    cmp r8, rcx
    jge .done
    mov r9, r15
    dec r9
    sub r9, r8
    movq xmm0, [mat_args + r9*8]
    mov rax, r8
    movsd [rbx + rax*8 + 16], xmm0
    inc r8
    jmp .fill
.done:
    mov rdi, rbx
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.badargs:
    mov rdi, e_args
    mov rsi, e_args_len
    call die_lin
.toomany:
    mov rdi, e_matvals
    mov rsi, e_matvals_len
    call die_lin

; =====================================================================
;  matmul_avx2(rdi=A, rsi=B, rdx=C) — i-k-j, 4 double за такт (FMA)
;  C уже обнулена mmap. Порядок i-k-j: строка B и C читаются линейно.
; =====================================================================
matmul_avx2:
    push rbp
    mov r12, rdi               ; A
    mov rbx, rsi               ; B
    mov r13, rdx               ; C
    mov r8, [r13]              ; M
    pxor xmm8, xmm8            ; start = 0
    jmp matmul_body

matmul_avx2_sub:               ; rdi=A, rsi=B, rdx=C, rcx=start, r8=end
    push rbp
    mov r12, rdi
    mov rbx, rsi
    mov r13, rdx
    movq xmm8, rcx             ; start (в регистре: reentrant для clone)
matmul_body:
    mov r9, [r13+8]            ; N
    mov r11, [r12+8]           ; K
    pxor xmm9, xmm9            ; jj = 0
.jblock:
    movq rax, xmm9
    cmp rax, r9
    jge .done
    lea rbp, [rax+128]          ; JB = 128 (блок по j)
    cmp rbp, r9
    jbe .jb_ok
    mov rbp, r9
.jb_ok:
    movq r14, xmm8             ; i = start
.i8:
    lea rax, [r14+8]
    cmp rax, r8
    jg .i4
    movq r15, xmm9             ; j = начало блока
.i8j:
    lea rax, [r15+4]
    cmp rax, rbp
    jg .i8tail
    vxorpd ymm4, ymm4, ymm4
    vxorpd ymm5, ymm5, ymm5
    vxorpd ymm6, ymm6, ymm6
    vxorpd ymm7, ymm7, ymm7
    vxorpd ymm10, ymm10, ymm10
    vxorpd ymm11, ymm11, ymm11
    vxorpd ymm12, ymm12, ymm12
    vxorpd ymm13, ymm13, ymm13
    xor r10d, r10d
    mov rdx, r11
    shl rdx, 3
.k8x4:
    cmp r10, r11
    jge .k8x4done
    mov rax, r10
    imul rax, r9
    add rax, r15
    vmovupd ymm14, [rbx+rax*8+16]    ; B[k, j..j+4]
    mov rax, r14
    imul rax, r11
    add rax, r10
    lea rcx, [r12+rax*8+16]          ; &A[i,k]
    vbroadcastsd ymm3, [rcx]
    vfmadd231pd ymm4, ymm3, ymm14
    vbroadcastsd ymm3, [rcx+rdx]
    vfmadd231pd ymm5, ymm3, ymm14
    vbroadcastsd ymm3, [rcx+rdx*2]
    vfmadd231pd ymm6, ymm3, ymm14
    lea rsi, [rdx+rdx*2]
    vbroadcastsd ymm3, [rcx+rsi]
    vfmadd231pd ymm7, ymm3, ymm14
    lea rsi, [rdx*4]
    vbroadcastsd ymm3, [rcx+rsi]
    vfmadd231pd ymm10, ymm3, ymm14
    add rsi, rdx
    vbroadcastsd ymm3, [rcx+rsi]
    vfmadd231pd ymm11, ymm3, ymm14
    add rsi, rdx
    vbroadcastsd ymm3, [rcx+rsi]
    vfmadd231pd ymm12, ymm3, ymm14
    add rsi, rdx
    vbroadcastsd ymm3, [rcx+rsi]
    vfmadd231pd ymm13, ymm3, ymm14
    inc r10
    jmp .k8x4
.k8x4done:
    mov rax, r14
    imul rax, r9
    add rax, r15
    lea rdi, [r13+rax*8+16]          ; &C[i,j]
    mov rdx, r9
    shl rdx, 3
    vmovupd [rdi], ymm4
    add rdi, rdx
    vmovupd [rdi], ymm5
    add rdi, rdx
    vmovupd [rdi], ymm6
    add rdi, rdx
    vmovupd [rdi], ymm7
    add rdi, rdx
    vmovupd [rdi], ymm10
    add rdi, rdx
    vmovupd [rdi], ymm11
    add rdi, rdx
    vmovupd [rdi], ymm12
    add rdi, rdx
    vmovupd [rdi], ymm13
    add r15, 4
    jmp .i8j
.i8tail:
    cmp r15, rbp
    jge .i8next
    push r14
.i8tcol:
    cmp r15, rbp
    jge .i8tcolend
    xor edi, edi
.i8trow:
    cmp rdi, 8
    jge .i8tnextcol
    lea rax, [r14+rdi]
    imul rax, r11
    lea rcx, [r12+rax*8+16]
    xorpd xmm0, xmm0
    xor r10d, r10d
.i8tk:
    cmp r10, r11
    jge .i8tkdone
    mov rax, r10
    imul rax, r9
    add rax, r15
    movsd xmm1, [rcx+r10*8]
    mulsd xmm1, [rbx+rax*8+16]
    addsd xmm0, xmm1
    inc r10
    jmp .i8tk
.i8tkdone:
    lea rax, [r14+rdi]
    imul rax, r9
    add rax, r15
    movsd [r13+rax*8+16], xmm0
    inc rdi
    jmp .i8trow
.i8tnextcol:
    inc r15
    jmp .i8tcol
.i8tcolend:
    pop r14
.i8next:
    add r14, 8
    jmp .i8
.i4:
    lea rax, [r14+4]
    cmp rax, r8
    jg .i1
    movq r15, xmm9             ; j = начало блока
.j8:
    lea rax, [r15+8]
    cmp rax, rbp
    jg .j4
    vxorpd ymm4, ymm4, ymm4
    vxorpd ymm5, ymm5, ymm5
    vxorpd ymm6, ymm6, ymm6
    vxorpd ymm7, ymm7, ymm7
    vxorpd ymm10, ymm10, ymm10
    vxorpd ymm11, ymm11, ymm11
    vxorpd ymm12, ymm12, ymm12
    vxorpd ymm13, ymm13, ymm13
    xor r10d, r10d             ; k
    mov rdx, r11
    shl rdx, 3                 ; K*8 — шаг между строками A
.k8:
    cmp r10, r11
    jge .k8done
    mov rax, r10
    imul rax, r9
    add rax, r15
    vmovupd ymm14, [rbx+rax*8+16]    ; B[k, j..j+4]
    vmovupd ymm15, [rbx+rax*8+48]    ; B[k, j+4..j+8]
    mov rax, r14
    imul rax, r11
    add rax, r10
    lea rcx, [r12+rax*8+16]          ; &A[i,k]
    vbroadcastsd ymm3, [rcx]
    vfmadd231pd ymm4, ymm3, ymm14
    vfmadd231pd ymm5, ymm3, ymm15
    vbroadcastsd ymm3, [rcx+rdx]
    vfmadd231pd ymm6, ymm3, ymm14
    vfmadd231pd ymm7, ymm3, ymm15
    vbroadcastsd ymm3, [rcx+rdx*2]
    vfmadd231pd ymm10, ymm3, ymm14
    vfmadd231pd ymm11, ymm3, ymm15
    lea rdi, [rdx+rdx*2]
    vbroadcastsd ymm3, [rcx+rdi]
    vfmadd231pd ymm12, ymm3, ymm14
    vfmadd231pd ymm13, ymm3, ymm15
    inc r10
    jmp .k8
.k8done:
    mov rax, r14
    imul rax, r9
    add rax, r15
    lea rdi, [r13+rax*8+16]          ; &C[i,j]
    mov rdx, r9
    shl rdx, 3                       ; N*8
    vmovupd [rdi], ymm4
    vmovupd [rdi+32], ymm5
    vmovupd [rdi+rdx], ymm6
    vmovupd [rdi+rdx+32], ymm7
    vmovupd [rdi+rdx*2], ymm10
    vmovupd [rdi+rdx*2+32], ymm11
    lea rsi, [rdx+rdx*2]
    vmovupd [rdi+rsi], ymm12
    vmovupd [rdi+rsi+32], ymm13
    add r15, 8
    jmp .j8
.j4:
    lea rax, [r15+4]
    cmp rax, rbp
    jg .jtail
    vxorpd ymm4, ymm4, ymm4
    vxorpd ymm5, ymm5, ymm5
    vxorpd ymm6, ymm6, ymm6
    vxorpd ymm7, ymm7, ymm7
    xor r10d, r10d             ; k
    mov rdx, r11
    shl rdx, 3
.k4:
    cmp r10, r11
    jge .k4done
    mov rax, r10
    imul rax, r9
    add rax, r15
    vmovupd ymm3, [rbx+rax*8+16]     ; B[k, j..j+4]
    mov rax, r14
    imul rax, r11
    add rax, r10
    lea rcx, [r12+rax*8+16]          ; &A[i,k]
    vbroadcastsd ymm0, [rcx]
    vfmadd231pd ymm4, ymm0, ymm3
    vbroadcastsd ymm0, [rcx+rdx]
    vfmadd231pd ymm5, ymm0, ymm3
    vbroadcastsd ymm0, [rcx+rdx*2]
    vfmadd231pd ymm6, ymm0, ymm3
    lea rdi, [rdx+rdx*2]
    vbroadcastsd ymm0, [rcx+rdi]
    vfmadd231pd ymm7, ymm0, ymm3
    inc r10
    jmp .k4
.k4done:
    mov rax, r14
    imul rax, r9
    add rax, r15
    lea rdi, [r13+rax*8+16]          ; &C[i,j]
    mov rdx, r9
    shl rdx, 3                       ; N*8
    vmovupd [rdi], ymm4
    vmovupd [rdi+rdx], ymm5
    vmovupd [rdi+rdx*2], ymm6
    lea rsi, [rdx+rdx*2]
    vmovupd [rdi+rsi], ymm7
    add r15, 4
    jmp .j4
.jtail:
    cmp r15, rbp
    jge .inext4
    xorpd xmm4, xmm4
    xorpd xmm5, xmm5
    xorpd xmm6, xmm6
    xorpd xmm7, xmm7
    xor r10d, r10d
.jtk:
    cmp r10, r11
    jge .jtdone
    mov rax, r10
    imul rax, r9
    add rax, r15
    movsd xmm3, [rbx+rax*8+16]
    mov rax, r14
    imul rax, r11
    add rax, r10
    lea rcx, [r12+rax*8+16]
    mov rdx, r11
    shl rdx, 3
    movsd xmm0, [rcx]
    mulsd xmm0, xmm3
    addsd xmm4, xmm0
    movsd xmm0, [rcx+rdx]
    mulsd xmm0, xmm3
    addsd xmm5, xmm0
    movsd xmm0, [rcx+rdx*2]
    mulsd xmm0, xmm3
    addsd xmm6, xmm0
    lea rdi, [rdx+rdx*2]
    movsd xmm0, [rcx+rdi]
    mulsd xmm0, xmm3
    addsd xmm7, xmm0
    inc r10
    jmp .jtk
.jtdone:
    mov rax, r14
    imul rax, r9
    add rax, r15
    lea rdi, [r13+rax*8+16]
    mov rdx, r9
    shl rdx, 3
    movsd [rdi], xmm4
    movsd [rdi+rdx], xmm5
    movsd [rdi+rdx*2], xmm6
    lea rsi, [rdx+rdx*2]
    movsd [rdi+rsi], xmm7
    inc r15
    jmp .jtail
.inext4:
    add r14, 4
    jmp .i4
.i1:
    cmp r14, r8
    jge .nextblock
    movq r15, xmm9
.i1j:
    cmp r15, rbp
    jge .i1next
    xorpd xmm0, xmm0
    xor r10d, r10d
.i1k:
    cmp r10, r11
    jge .i1kdone
    mov rax, r14
    imul rax, r11
    add rax, r10
    movsd xmm1, [r12+rax*8+16]
    mov rax, r10
    imul rax, r9
    add rax, r15
    mulsd xmm1, [rbx+rax*8+16]
    addsd xmm0, xmm1
    inc r10
    jmp .i1k
.i1kdone:
    mov rax, r14
    imul rax, r9
    add rax, r15
    movsd [r13+rax*8+16], xmm0
    inc r15
    jmp .i1j
.i1next:
    inc r14
    jmp .i1
.nextblock:
    movq rax, xmm9
    add rax, 128
    movq xmm9, rax
    jmp .jblock
.done:
    vzeroupper
    pop rbp
    ret

; ---------------------------------------------------------------------
;  matmul_parallel(A, B, C) -> rax=1 (готово) | 0 (обычный путь)
;  N = ncpu() (<= MAXCPU, <= M); chunk = ceil(M/N); участник i считает
;  строки [i*chunk, min((i+1)*chunk, M)), родитель — i=0.
;  clone(CLONE_VM|FS|FILES|SIGCHLD), общая память, без fork/COW/pipe.
;  Порог M >= 96 выбран замером на 2 vCPU (ниже overhead не окупается).
;  N == 1 или M < порога -> обычный однопоточный путь.
; ---------------------------------------------------------------------
matmul_parallel:
    push rbp
    push rbx
    push r12
    push r13
    push r14
    push r15
    sub rsp, 8                 ; локальный wait_status (rsp = 16-выровнен)
    mov r12, rdi               ; A
    mov rbx, rsi               ; B
    mov r13, rdx               ; C
    mov r14, [r13]             ; M
    call cpu_detect
    mov r15, [cpu_eff]         ; N
    mov rax, [mp_force_n]      ; bench: принудительное N (<= ncpu)
    test rax, rax
    jz .n_eff
    cmp rax, r15
    jg .n_eff
    mov r15, rax
.n_eff:
    cmp r15, MAXCPU
    jle .n_max_ok
    mov r15, MAXCPU
.n_max_ok:
    cmp r15, r14
    jle .n_m_ok
    mov r15, r14
.n_m_ok:
    cmp r15, 1
    jle .no
    cmp r14, 96
    jl .no
    ; chunk = ceil(M/N), границы кратны 8 (одинаковый i8-путь с N=1)
    mov rax, r14
    add rax, r15
    dec rax
    xor edx, edx
    div r15
    add rax, 7
    and rax, -8
    mov rbp, rax
    mov [mp_chunk], rax
    ; N_used = ceil(M/chunk) <= N
    mov rax, r14
    add rax, rbp
    dec rax
    xor edx, edx
    div rbp
    mov r15, rax
    cmp r15, MAXCPU
    jle .nu_ok
    mov r15, MAXCPU
.nu_ok:
    cmp r15, 1
    jle .no
    mov [mp_n], r15
    mov qword [mp_spawned], 0
    ; --- дети i = 1 .. N-1 ---
    mov r15, 1
.spawn:
    cmp r15, [mp_n]
    jge .spawn_done
    lea rsi, [mp_stacks]
    mov rax, r15
    dec rax
    imul rax, CHILD_STACK
    add rsi, rax
    add rsi, CHILD_STACK
    and rsi, -16
    mov edi, 0x711             ; CLONE_VM|FS|FILES|SIGCHLD (без SIGHAND)
    xor edx, edx
    xor r10d, r10d
    xor r8d, r8d
    mov rax, SYS_CLONE
    syscall
    test rax, rax
    js .fail
    jz .child
    lea rcx, [mp_pids]
    mov [rcx + r15*8 - 8], rax
    inc qword [mp_spawned]
    inc r15
    jmp .spawn
.spawn_done:
    ; --- родитель: строки [0, chunk) ---
    mov rdi, r12
    mov rsi, rbx
    mov rdx, r13
    xor ecx, ecx
    mov r8, rbp
    cmp r8, r14
    jle .p_end
    mov r8, r14
.p_end:
    call matmul_avx2_sub
    ; --- ждать всех детей (локальный статус) ---
    xor r15d, r15d
.wait_loop:
    mov rax, [mp_n]
    dec rax
    cmp r15, rax
    jge .wait_done
    lea rcx, [mp_pids]
    mov rdi, [rcx + r15*8]
    mov rsi, rsp
    xor edx, edx
    xor r10d, r10d
    mov rax, SYS_WAIT4
    syscall
    test rax, rax
    js .fail
    cmp qword [rsp], 0
    jne .fail
    inc r15
    jmp .wait_loop
.wait_done:
    mov eax, 1
    jmp .out
.fail:
    ; дождаться уже запущенных детей, чтобы они не писали C после возврата
    xor r15d, r15d
.drain:
    cmp r15, [mp_spawned]
    jge .fail_done
    lea rcx, [mp_pids]
    mov rdi, [rcx + r15*8]
    mov rsi, rsp
    xor edx, edx
    xor r10d, r10d
    mov rax, SYS_WAIT4
    syscall
    inc r15
    jmp .drain
.fail_done:
    xor eax, eax
    jmp .out
.child:
    ; r15 = i, r14 = M, [mp_chunk] = chunk
    mov rax, r15
    imul rax, [mp_chunk]       ; start
    mov rcx, rax
    add rax, [mp_chunk]        ; end
    cmp rax, r14
    jle .c_end
    mov rax, r14
.c_end:
    mov r8, rax
    mov rdi, r12
    mov rsi, rbx
    mov rdx, r13
    call matmul_avx2_sub
    xor edi, edi
    mov rax, SYS_EXIT
    syscall
.no:
    xor eax, eax
.out:
    add rsp, 8
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    pop rbp
    ret

; ---------------------------------------------------------------------
;  read_full(rdi=fd, rsi=buf, rdx=len) -> rax = прочитано
; ---------------------------------------------------------------------
read_full:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, rdx
.loop:
    test rbx, rbx
    jz .done
    mov rdi, r12
    mov rsi, r13
    mov rdx, rbx
    mov rax, SYS_READ
    syscall
    test rax, rax
    jle .done
    add r13, rax
    sub rbx, rax
    jmp .loop
.done:
    pop r13
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------
; =====================================================================
;  matmul(a, b)
; =====================================================================
b_matmul:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_mat               ; B
    mov rbx, rdi
    call pop_mat               ; A
    mov r12, rdi
    mov rax, [r12+8]           ; A.cols
    cmp rax, [rbx]             ; B.rows
    jne .dim
    mov rdi, [r12]             ; rows
    mov rsi, [rbx+8]           ; cols
    call mkmatrix
    mov r13, rax               ; C
    cmp byte [has_avx2], 0
    je .scalar
    mov rdi, r12
    mov rsi, rbx
    mov rdx, r13
    call matmul_parallel
    test rax, rax
    jnz .done
    mov rdi, r12
    mov rsi, rbx
    mov rdx, r13
    call matmul_avx2
    jmp .done
.scalar:
    xor r14d, r14d             ; i
.li:
    cmp r14, [r12]
    jge .done
    xor r15d, r15d             ; j
.lj:
    cmp r15, [rbx+8]
    jge .nexti
    xorps xmm0, xmm0           ; acc
    xor r10d, r10d             ; k
.lk:
    mov rax, [r12+8]
    cmp r10, rax
    jge .kend
    mov rax, r14
    imul rax, [r12+8]
    add rax, r10
    movsd xmm1, [r12 + rax*8 + 16]
    mov rax, r10
    imul rax, [rbx+8]
    add rax, r15
    movsd xmm2, [rbx + rax*8 + 16]
    mulsd xmm1, xmm2
    addsd xmm0, xmm1
    inc r10
    jmp .lk
.kend:
    mov rax, r14
    imul rax, [r13+8]
    add rax, r15
    movsd [r13 + rax*8 + 16], xmm0
    inc r15
    jmp .lj
.nexti:
    inc r14
    jmp .li
.done:
    mov rdi, 1
    mov rsi, r12
    mov rdx, rbx
    mov rcx, r13
    xor r8d, r8d
    call tape_record
    mov rdi, r13
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.dim:
    mov rdi, e_dimmm
    mov rsi, e_dimmm_len
    call die_lin

; =====================================================================
;  addm / subm / mulm — поэлементные операции (через ewise)
; =====================================================================
b_addm:
    ARITY 2
    mov edi, 1
    jmp ewise
b_subm:
    ARITY 2
    mov edi, 2
    jmp ewise
b_mulm:
    ARITY 2
    mov edi, 3
    jmp ewise

ewise:                         ; rdi = код: 1=+ 2=- 3=*
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    call pop_mat               ; B
    mov rbx, rdi
    call pop_mat               ; A
    mov r13, rdi
    ; --- v0.4 G3: broadcast-совместимость форм ---
    ; r = max(ra,rb), если ra==rb или одна из них == 1; иначе ошибка
    mov rax, [r13]
    mov rcx, [rbx]
    cmp rax, rcx
    je .r_ok
    cmp rax, 1
    je .r_b
    cmp rcx, 1
    je .r_a
    jmp .dim
.r_a:
    mov [ew_r], rax
    jmp .c_calc
.r_b:
    mov [ew_r], rcx
    jmp .c_calc
.r_ok:
    mov [ew_r], rax
.c_calc:
    mov rax, [r13+8]
    mov rcx, [rbx+8]
    cmp rax, rcx
    je .c_ok
    cmp rax, 1
    je .c_b
    cmp rcx, 1
    je .c_a
    jmp .dim
.c_a:
    mov [ew_c], rax
    jmp .alloc
.c_b:
    mov [ew_c], rcx
    jmp .alloc
.c_ok:
    mov [ew_c], rax
.alloc:
    mov rdi, [ew_r]
    mov rsi, [ew_c]
    call mkmatrix
    mov r14, rax               ; C
    xor r8d, r8d               ; i
.iloop:
    cmp r8, [ew_r]
    jge .done
    xor r9d, r9d               ; j
.jloop:
    cmp r9, [ew_c]
    jge .nexti
    ; --- индекс A: (ra==1?0:i)*ca + (ca==1?0:j) ---
    xor rax, rax
    cmp qword [r13], 1
    je .a_row
    mov rax, r8
    imul rax, [r13+8]
.a_row:
    cmp qword [r13+8], 1
    je .a_idx
    add rax, r9
.a_idx:
    ; --- индекс B ---
    xor rcx, rcx
    cmp qword [rbx], 1
    je .b_row
    mov rcx, r8
    imul rcx, [rbx+8]
.b_row:
    cmp qword [rbx+8], 1
    je .b_idx
    add rcx, r9
.b_idx:
    movsd xmm0, [r13 + rax*8 + 16]
    movsd xmm1, [rbx + rcx*8 + 16]
    cmp r12, 1
    je .add
    cmp r12, 2
    je .sub
    mulsd xmm0, xmm1
    jmp .st
.add:
    addsd xmm0, xmm1
    jmp .st
.sub:
    subsd xmm0, xmm1
.st:
    mov rdx, r8
    imul rdx, [ew_c]
    add rdx, r9
    movsd [r14 + rdx*8 + 16], xmm0
    inc r9
    jmp .jloop
.nexti:
    inc r8
    jmp .iloop
.done:
    lea rdi, [r12+1]
    mov rsi, r13
    mov rdx, rbx
    mov rcx, r14
    xor r8d, r8d
    call tape_record
    mov rdi, r14
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.dim:
    mov rdi, e_dimew
    mov rsi, e_dimew_len
    call die_lin

; =====================================================================
;  scalem(a, k) — умножение матрицы на число
; =====================================================================
b_scalem:
    ARITY 2
    push rbx
    push r12
    call pop_num               ; k
    movsd xmm3, xmm0
    call pop_mat               ; a
    mov rbx, rdi
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call mkmatrix
    mov r12, rax
    mov rcx, [rbx]
    imul rcx, [rbx+8]
    lea rdx, [rbx+16]
    lea r8, [r12+16]
.l:
    test rcx, rcx
    jz .done
    movsd xmm0, [rdx]
    mulsd xmm0, xmm3
    movsd [r8], xmm0
    add rdx, 8
    add r8, 8
    dec rcx
    jmp .l
.done:
    mov rdi, 5
    mov rsi, rbx
    xor edx, edx
    mov rcx, r12
    movq r8, xmm3
    call tape_record
    mov rdi, r12
    call push_mat
    pop r12
    pop rbx
    ret

; =====================================================================
;  tanhm(a) / dtanhm(a) — поэлементные активации (через map_m)
; =====================================================================
b_tanhm:
    ARITY 1
    mov edi, 1
    jmp map_m
b_dtanhm:
    ARITY 1
    mov edi, 2
    jmp map_m

; ---------------------------------------------------------------------
;  sig_d(xmm0) -> xmm0 = 1/(1+e^-x)
; ---------------------------------------------------------------------
sig_d:
    xorpd xmm1, xmm1
    subsd xmm1, xmm0           ; -x
    movsd xmm0, xmm1
    call exp_d
    addsd xmm0, [c_1]
    movsd xmm1, [c_1]
    divsd xmm1, xmm0
    movsd xmm0, xmm1
    ret

map_m:                         ; rdi = 1 tanh, 2 tanh', 3 relu, 4 sigmoid, 5 relu', 6 sigmoid'
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r13, rdi
    call pop_mat
    mov rbx, rdi
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call mkmatrix
    mov r12, rax
    mov rax, [rbx]
    imul rax, [rbx+8]
    mov [map_cnt], rax         ; счётчик в память: tanh_d портит rax/rdx/r10
    lea r14, [rbx+16]          ; источник в callee-saved
    lea r15, [r12+16]          ; приёмник в callee-saved
.l:
    cmp qword [map_cnt], 0
    jle .done
    movsd xmm0, [r14]
    cmp r13, 1
    je .m_tanh
    cmp r13, 2
    je .m_dtanh
    cmp r13, 3
    je .m_relu
    cmp r13, 4
    je .m_sig
    cmp r13, 5
    je .m_drelu
    ; 6: sigmoid'(x) = s*(1-s)
    call sig_d
    movsd xmm1, xmm0
    movsd xmm2, [c_1]
    subsd xmm2, xmm1
    mulsd xmm0, xmm2
    jmp .st
.m_tanh:
    call tanh_d
    jmp .st
.m_dtanh:
    call tanh_d
    movsd xmm1, xmm0
    mulsd xmm1, xmm1
    movsd xmm0, [c_1]
    subsd xmm0, xmm1
    jmp .st
.m_relu:
    xorpd xmm1, xmm1
    maxsd xmm0, xmm1
    jmp .st
.m_sig:
    call sig_d
    jmp .st
.m_drelu:
    xorpd xmm1, xmm1
    comisd xmm0, xmm1
    jbe .m_zero
    movsd xmm0, [c_1]
    jmp .st
.m_zero:
    xorpd xmm0, xmm0
.st:
    movsd [r15], xmm0
    add r14, 8
    add r15, 8
    dec qword [map_cnt]
    jmp .l
.done:
    cmp r13, 3
    je .rec_relu
    cmp r13, 4
    je .rec_sig
    cmp r13, 1
    jne .norec
    mov rdi, 6
    jmp .rec
.rec_relu:
    mov rdi, 12
    jmp .rec
.rec_sig:
    mov rdi, 13
.rec:
    mov rsi, rbx
    xor edx, edx
    mov rcx, r12
    xor r8d, r8d
    call tape_record
.norec:
    mov rdi, r12
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; внутренние обработчики для backward (вызываются через ag_un)
map_drelu:
    ARITY 1
    mov edi, 5
    jmp map_m
map_dsig:
    ARITY 1
    mov edi, 6
    jmp map_m


; =====================================================================
;  v0.6.3: математика и nn-помощники
; =====================================================================
b_abs:
    ARITY 1
    call pop_num
    movq rax, xmm0
    mov rdx, 0x7fffffffffffffff
    and rax, rdx
    movq xmm0, rax
    call push_num
    ret

b_sqrt:
    ARITY 1
    call pop_num
    sqrtsd xmm0, xmm0
    call push_num
    ret

b_log:
    ARITY 1
    call pop_num
    xorpd xmm1, xmm1
    comisd xmm0, xmm1
    jbe .bad
    ; ln(x) = ln(2) * log2(x), fyl2x = st(1)*log2(st(0))
    sub rsp, 16
    movsd [rsp], xmm0
    fldln2
    fld qword [rsp]
    fyl2x
    fstp qword [rsp]
    movsd xmm0, [rsp]
    add rsp, 16
    call push_num
    ret
.bad:
    movsd xmm0, [c_mbig]
    call push_num
    ret

b_floor:
    ARITY 1
    call pop_num
    roundsd xmm0, xmm0, 0x09   ; floor
    call push_num
    ret

b_ceil:
    ARITY 1
    call pop_num
    roundsd xmm0, xmm0, 0x0A   ; ceil
    call push_num
    ret

b_min:
    ARITY 2
    call pop_num
    movsd xmm1, xmm0
    call pop_num               ; a in xmm0, b in xmm1 (order: pushed a,b -> pop b,a)
    minsd xmm0, xmm1
    call push_num
    ret

b_max:
    ARITY 2
    call pop_num
    movsd xmm1, xmm0
    call pop_num
    maxsd xmm0, xmm1
    call push_num
    ret

; ---------------------------------------------------------------------
;  gcd(a,b) -> НОД целых (алгоритм Евклида); знаки игнорируются
; ---------------------------------------------------------------------
b_gcd:
    ARITY 2
    call pop_num
    cvttsd2si ecx, xmm0        ; b
    call pop_num
    cvttsd2si eax, xmm0        ; a
    test ecx, ecx
    jns .b_pos
    neg ecx
.b_pos:
    test eax, eax
    jns .a_pos
    neg eax
.a_pos:
.g_loop:
    test ecx, ecx
    jz .g_done
    xor edx, edx
    div ecx                    ; edx = a % b
    mov eax, ecx               ; a <- b
    mov ecx, edx               ; b <- remainder
    jmp .g_loop
.g_done:
    cvtsi2sd xmm0, eax
    call push_num
    ret

b_relu:
    ARITY 1
    call pop_val
    cmp rax, TAG_MAT
    je .mat
    ; scalar
    movq xmm0, rdx
    xorpd xmm1, xmm1
    maxsd xmm0, xmm1
    call push_num
    ret
.mat:
    mov rdi, rdx
    call push_mat
    mov edi, 3
    jmp map_m

b_sigmoid:
    ARITY 1
    call pop_val
    cmp rax, TAG_MAT
    je .mat
    movq xmm0, rdx
    call sig_d
    call push_num
    ret
.mat:
    mov rdi, rdx
    call push_mat
    mov edi, 4
    jmp map_m

b_argmax:
    ARITY 1
    call pop_mat
    mov rcx, [rdi]
    imul rcx, [rdi+8]          ; total elements
    test rcx, rcx
    jz .zero
    lea rsi, [rdi+16]
    movsd xmm0, [rsi]
    xor rax, rax
    mov rdx, 1
.loop:
    cmp rdx, rcx
    jge .done
    movsd xmm1, [rsi + rdx*8]
    comisd xmm1, xmm0
    jbe .next
    movsd xmm0, xmm1
    mov rax, rdx
.next:
    inc rdx
    jmp .loop
.done:
    cvtsi2sd xmm0, rax
    call push_num
    ret
.zero:
    xorps xmm0, xmm0
    call push_num
    ret

; =====================================================================
;  argmaxrow(P, r) — индекс максимума в строке r (0-based)
;  Нативный аналог цикла argmax_row в neiro (V итераций на строку):
;  нужен для accuracy в neiromantik, где интерпретируемый цикл съедал
;  ~28% времени эпохи.
; =====================================================================
b_argmaxrow:
    ARITY 2
    push rbx
    push r12
    push r13
    call pop_num               ; r
    cvttsd2si r12, xmm0
    call pop_mat               ; P
    mov rbx, rdi
    cmp r12, 0
    jl .oob
    cmp r12, [rbx]
    jge .oob
    mov r13, [rbx+8]           ; cols
    test r13, r13
    jz .zero
    mov rax, r12
    imul rax, r13
    lea rsi, [rbx + rax*8 + 16]
    movsd xmm0, [rsi]
    xor eax, eax               ; best index
    mov rdx, 1
.loop:
    cmp rdx, r13
    jge .done
    movsd xmm1, [rsi + rdx*8]
    comisd xmm1, xmm0
    jbe .next
    movsd xmm0, xmm1
    mov rax, rdx
.next:
    inc rdx
    jmp .loop
.done:
    cvtsi2sd xmm0, rax
    call push_num
    pop r13
    pop r12
    pop rbx
    ret
.zero:
    xorps xmm0, xmm0
    call push_num
    pop r13
    pop r12
    pop rbx
    ret
.oob:
    mov rdi, e_oob
    mov rsi, e_oob_len
    call die_lin

; =====================================================================
;  codepoints(s) -> матрица n×1 кодовых точек UTF-8 (один проход по байтам).
;  Нативный аналог цикла `for i in 0..slen(s): schr(s,i)`. schr каждый вызов
;  заново считает utf8_len + utf8_char_off => O(n) на символ, O(n^2) на цикл.
;  Здесь один проход => O(n) суммарно. Кодовая точка ≤ 0x10FFFF точно
;  представима во float64 (мантисса 52 бита), потерь нет.
; =====================================================================
b_codepoints:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; {byte_len, bytes...}
    lea rdi, [r12+8]
    mov rsi, [r12]
    call utf8_len              ; rax = число кодовых точек
    mov r13, rax
    mov rdi, r13
    mov rsi, 1
    call mkmatrix
    mov rbx, rax               ; матрица n×1
    xor r14, r14               ; индекс кодовой точки
    xor r10, r10               ; индекс байта
.loop:
    cmp r10, [r12]
    jge .done
    movzx eax, byte [r12+8+r10] ; lead byte
    test al, 0x80
    jz .one
    mov ecx, eax
    and ecx, 0xE0
    cmp ecx, 0xC0
    je .two
    and ecx, 0xF0
    cmp ecx, 0xE0
    je .three
    mov r15d, 4
    jmp .have_len
.one:
    mov r15d, 1
    jmp .have_len
.two:
    mov r15d, 2
    jmp .have_len
.three:
    mov r15d, 3
.have_len:
    lea rdi, [r12+8+r10]
    call utf8_decode           ; rax = кодовая точка (портит rax/rcx/rdi)
    cvtsi2sd xmm0, rax
    movsd [rbx + r14*8 + 16], xmm0
    inc r14
    add r10, r15
    jmp .loop
.done:
    mov rdi, rbx
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  tanh(x) / exp(x) — скалярные функции
; =====================================================================
b_tanh:
    ARITY 1
    call pop_num
    call tanh_d
    call push_num
    ret

b_exp:
    ARITY 1
    call pop_num
    call exp_d
    call push_num
    ret

; =====================================================================
;  transpose(a)
; =====================================================================
b_transpose:
    ARITY 1
    push rbx
    push r12
    call pop_mat
    mov rbx, rdi
    mov rdi, [rbx+8]           ; rows = cols(a)
    mov rsi, [rbx]             ; cols = rows(a)
    call mkmatrix
    mov r12, rax
    xor r8d, r8d               ; i
.li:
    cmp r8, [rbx]
    jge .done
    xor r9d, r9d               ; j
.lj:
    cmp r9, [rbx+8]
    jge .nexti
    mov rax, r8
    imul rax, [rbx+8]
    add rax, r9
    movsd xmm0, [rbx + rax*8 + 16]
    mov rcx, r9
    imul rcx, [r12+8]
    add rcx, r8
    movsd [r12 + rcx*8 + 16], xmm0
    inc r9
    jmp .lj
.nexti:
    inc r8
    jmp .li
.done:
    mov rdi, 7
    mov rsi, rbx
    xor edx, edx
    mov rcx, r12
    xor r8d, r8d
    call tape_record
    mov rdi, r12
    call push_mat
    pop r12
    pop rbx
    ret

; =====================================================================
;  rowslice(m, r0, n) — срез строк [r0, r0+n) матрицы m: результат n×cols(m).
;  0.7.0.6: узел ленты op=15 (in1=m, in2=r0 int64, aux=n int64); backward
;  раздаёт G(out) в строки r0..r0+n-1 градиента m (rs_adjoint), остальные —
;  нули. Нативная замена циклу setat (pos_slice): C-скорость копия и
;  градиент течёт в исходную матрицу. r0/n — целые (дробная часть
;  отбрасывается); границы: 0<=r0, 0<=n, r0+n<=rows(m), иначе e_oob.
; =====================================================================
b_rowslice:
    ARITY 3
    push rbx
    push r12
    push r13
    push r14
    call pop_num               ; n
    cvttsd2si r13, xmm0
    call pop_num               ; r0
    cvttsd2si r12, xmm0
    call pop_mat               ; m
    mov rbx, rdi
    test r12, r12
    js .bad
    test r13, r13
    js .bad
    mov rax, r12
    add rax, r13
    cmp rax, [rbx]             ; r0+n <= rows(m)
    jg .bad
    mov rdi, r13
    mov rsi, [rbx+8]
    call mkmatrix              ; out = n×cols (нули); r13 не трогает
    test r13, r13
    jz .record                 ; n=0: пустой срез, копировать нечего
    mov rcx, r13
    imul rcx, [rbx+8]          ; n*cols элементов
    lea rsi, [rbx+16]          ; src: данные m
    mov rdx, r12
    imul rdx, [rbx+8]
    shl rdx, 3
    add rsi, rdx               ; src += r0*cols*8 (rep movsq читает RSI!)
    lea rdi, [rax+16]          ; dst: данные out
    rep movsq
.record:
    mov r14, rax               ; сохраняем out: tape_record портит rax!
    mov rdi, 15                ; op=rowslice
    mov rsi, rbx               ; in1 = m
    mov rdx, r12               ; in2 = r0 (int64-биты)
    mov rcx, rax               ; out
    mov r8, r13                ; aux = n (int64-биты)
    call tape_record
    mov rdi, r14
    call push_mat
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.bad:
    mov rdi, e_oob
    mov rsi, e_oob_len
    call die_lin

; --- rs_adjoint(rdi = Gout, rsi = m, rdx = r0 int64, rcx = n int64) -> rax = GM ---
; GM: нулевая матрица формы m; строки [r0, r0+n) скопированы из Gout.
; Сохраняет rbx/r12-r15 — безопасно внутри backward-цикла (mkmatrix и
; mat_reg r13-r15 не портят; rep movsq трогает только rcx/rdi/rsi).
rs_adjoint:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi               ; Gout
    mov r13, rsi               ; m
    mov r14, rdx               ; r0
    mov r15, rcx               ; n
    test r14, r14
    js .bad
    test r15, r15
    js .bad
    mov rax, r14
    add rax, r15
    cmp rax, [r13]             ; r0+n <= rows(m)
    jg .bad
    mov rax, [r12]
    cmp rax, r15               ; rows(Gout) == n
    jne .bad
    mov rax, [r12+8]
    cmp rax, [r13+8]           ; cols(Gout) == cols(m)
    jne .bad
    mov rdi, [r13]
    mov rsi, [r13+8]
    call mkmatrix              ; GM = нули формы m
    test r15, r15
    jz .done
    mov rcx, r15
    imul rcx, [r12+8]          ; n*cols элементов
    lea rsi, [r12+16]          ; src: данные Gout
    mov rdx, r14
    imul rdx, [r12+8]
    shl rdx, 3
    lea rdi, [rax+16]          ; dst: данные GM
    add rdi, rdx               ; dst += r0*cols*8 (rep movsq пишет в RDI!)
    rep movsq
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.bad:
    mov rdi, e_oob
    mov rsi, e_oob_len
    call die_lin

; =====================================================================
;  mean(a) — среднее всех элементов
; =====================================================================
b_mean:
    ARITY 1
    push rbx
    call pop_mat
    mov rbx, rdi
    mov rcx, [rbx]
    imul rcx, [rbx+8]
    test rcx, rcx
    jz .zero
    mov r9, rcx
    xorps xmm2, xmm2
    lea rdx, [rbx+16]
.l:
    addsd xmm2, [rdx]
    add rdx, 8
    dec rcx
    jnz .l
    cvtsi2sd xmm1, r9
    divsd xmm2, xmm1
    movsd xmm0, xmm2
    call push_num
    pop rbx
    ret
.zero:
    xorps xmm0, xmm0
    call push_num
    pop rbx
    ret

; =====================================================================
;  rows(a) / cols(a)
; =====================================================================
b_rows:
    ARITY 1
    call pop_mat
    cvtsi2sd xmm0, [rdi]
    call push_num
    ret

b_cols:
    ARITY 1
    call pop_mat
    cvtsi2sd xmm0, [rdi+8]
    call push_num
    ret

; =====================================================================
;  at(a, i, j) — элемент матрицы
; =====================================================================
b_at:
    ARITY 3
    push rbx
    push r12
    push r13
    call pop_num               ; j
    cvttsd2si r12, xmm0
    call pop_num               ; i
    cvttsd2si r13, xmm0
    call pop_mat               ; a
    mov rbx, rdi
    cmp r13, 0
    jl .oob
    cmp r13, [rbx]
    jge .oob
    cmp r12, 0
    jl .oob
    cmp r12, [rbx+8]
    jge .oob
    mov rax, r13
    imul rax, [rbx+8]
    add rax, r12
    movsd xmm0, [rbx + rax*8 + 16]
    call push_num
    pop r13
    pop r12
    pop rbx
    ret
.oob:
    mov rdi, e_oob
    mov rsi, e_oob_len
    call die_lin

; =====================================================================
;  setat(a, i, j, v) — записать элемент, вернуть матрицу
; =====================================================================
b_setat:
    ARITY 4
    push rbx
    push r12
    push r13
    call pop_num               ; v
    movsd xmm3, xmm0
    call pop_num               ; j
    cvttsd2si r12, xmm0
    call pop_num               ; i
    cvttsd2si r13, xmm0
    call pop_mat               ; a
    mov rbx, rdi
    cmp r13, 0
    jl .oob
    cmp r13, [rbx]
    jge .oob
    cmp r12, 0
    jl .oob
    cmp r12, [rbx+8]
    jge .oob
    mov rax, r13
    imul rax, [rbx+8]
    add rax, r12
    movsd [rbx + rax*8 + 16], xmm3
    mov rdi, rbx
    call push_mat
    pop r13
    pop r12
    pop rbx
    ret
.oob:
    mov rdi, e_oob
    mov rsi, e_oob_len
    call die_lin

; =====================================================================
;  v0.4 G3: sum(a, axis) — 0: по столбцам (1×c), 1: по строкам (r×1)
; =====================================================================
b_sum:
    ARITY 2
    call pop_num
    cvttsd2si rax, xmm0
    cmp rax, 0
    je .axis0
    cmp rax, 1
    je .axis1
    mov rdi, e_axis
    mov rsi, e_axis_len
    call die_lin
.axis0:
    jmp b_colsum.core
.axis1:
    jmp b_rowsum.core

; =====================================================================
;  colsum(a) — суммы по столбцам (1 на c) / rowsum(a) — по строкам (r на 1)
; =====================================================================
b_colsum:
    ARITY 1
.core:
    push rbx
    push r12
    call pop_mat
    mov rbx, rdi
    mov edi, 1
    mov rsi, [rbx+8]
    call mkmatrix
    mov r12, rax
    xor r8d, r8d               ; j
.lj:
    cmp r8, [rbx+8]
    jge .done
    xorps xmm2, xmm2
    xor r9d, r9d               ; i
.li:
    cmp r9, [rbx]
    jge .lend
    mov rax, r9
    imul rax, [rbx+8]
    add rax, r8
    addsd xmm2, [rbx + rax*8 + 16]
    inc r9
    jmp .li
.lend:
    mov rax, r8
    movsd [r12 + rax*8 + 16], xmm2
    inc r8
    jmp .lj
.done:
    mov rdi, 8
    mov rsi, rbx
    xor edx, edx
    mov rcx, r12
    xor r8d, r8d
    call tape_record
    mov rdi, r12
    call push_mat
    pop r12
    pop rbx
    ret

b_rowsum:
    ARITY 1
.core:
    push rbx
    push r12
    call pop_mat
    mov rbx, rdi
    mov rdi, [rbx]
    mov esi, 1
    call mkmatrix
    mov r12, rax
    xor r8d, r8d               ; i
.li:
    cmp r8, [rbx]
    jge .done
    xorps xmm2, xmm2
    xor r9d, r9d               ; j
.lj:
    cmp r9, [rbx+8]
    jge .lend
    mov rax, r8
    imul rax, [rbx+8]
    add rax, r9
    addsd xmm2, [rbx + rax*8 + 16]
    inc r9
    jmp .lj
.lend:
    mov rax, r8
    movsd [r12 + rax*8 + 16], xmm2
    inc r8
    jmp .li
.done:
    mov rdi, 9
    mov rsi, rbx
    xor edx, edx
    mov rcx, r12
    xor r8d, r8d
    call tape_record
    mov rdi, r12
    call push_mat
    pop r12
    pop rbx
    ret

; =====================================================================
;  v0.4 G3: softmax(a) — построчно; каждая строка — один пример
;  стабильно: exp(x - max) / sum(exp(x - max))
; =====================================================================
b_softmax:
    ARITY 1
    push rbx
    push r12
    push r14
    push r15
    call pop_mat
    mov rbx, rdi
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call mkmatrix
    mov r12, rax
    xor r14d, r14d             ; i
.rowl:
    cmp r14, [rbx]
    jge .done
    cmp qword [rbx+8], 0
    je .nextrow
    mov rax, r14
    imul rax, [rbx+8]
    mov [sm_row], rax
    movsd xmm0, [rbx + rax*8 + 16]
    movsd [sm_max], xmm0
    mov r15, 1
.maxl:
    cmp r15, [rbx+8]
    jge .maxd
    mov rax, [sm_row]
    add rax, r15
    movsd xmm0, [rbx + rax*8 + 16]
    maxsd xmm0, [sm_max]
    movsd [sm_max], xmm0
    inc r15
    jmp .maxl
.maxd:
    movsd xmm0, [c_0]
    movsd [sm_sum], xmm0
    xor r15d, r15d
.expl:
    cmp r15, [rbx+8]
    jge .expd
    mov rax, [sm_row]
    add rax, r15
    movsd xmm0, [rbx + rax*8 + 16]
    subsd xmm0, [sm_max]
    call exp_d
    mov rax, [sm_row]
    add rax, r15
    movsd [r12 + rax*8 + 16], xmm0
    addsd xmm0, [sm_sum]
    movsd [sm_sum], xmm0
    inc r15
    jmp .expl
.expd:
    xor r15d, r15d
.divl:
    cmp r15, [rbx+8]
    jge .nextrow
    mov rax, [sm_row]
    add rax, r15
    movsd xmm0, [r12 + rax*8 + 16]
    divsd xmm0, [sm_sum]
    movsd [r12 + rax*8 + 16], xmm0
    inc r15
    jmp .divl
.nextrow:
    inc r14
    jmp .rowl
.done:
    mov rdi, 10
    mov rsi, rbx
    xor edx, edx
    mov rcx, r12
    xor r8d, r8d
    call tape_record
    mov rdi, r12
    call push_mat
    pop r15
    pop r14
    pop r12
    pop rbx
    ret

; =====================================================================
;  v0.7 long-context: attn(q, k, v) — tiled scaled dot-product attention
;  q: [T,D], k: [B,D], v: [B,Dv] -> [T,Dv].
;  scores = softmax(q·k^T / sqrt(D)), output = scores·v.
;  Память: O(ATTN_TILE*B), а не O(T*B). Inference-only: в ленту autograd
;  не пишем (для обучения используется обычный matmul+softmax).
; =====================================================================
attn_release:                 ; rdi = матрица, вернуть в пул/arm mfree
    mov rax, [mfree_n]
    cmp rax, 4096
    jge .done
    lea r10, [mfree]
    mov [r10 + rax*8], rdi
    inc qword [mfree_n]
    call mat_unreg
.done:
    ret

b_attn:
    ; v0.7.0.4: 3 аргумента — как раньше (B = rows(k)); 4-й аргумент n
    ; ограничивает число ключей. Это нужно KV-кэшу: матрица выделена на
    ; cap = n0 + steps строк заранее, а attention должен видеть только
    ; реально заполненный префикс length=n.
    push rbx
    push r12
    push r13
    push r14
    push r15
    cmp qword [cb_argc], 3
    je .argc3
    cmp qword [cb_argc], 4
    jne .argc_bad
    call pop_num               ; n (4-й аргумент, верхушка стека)
    cvttsd2si rax, xmm0
    mov [at_blim], rax
    jmp .argc_done
.argc3:
    mov qword [at_blim], -1
.argc_done:
    call pop_mat               ; V
    mov r15, rdi
    call pop_mat               ; K
    mov r14, rdi
    call pop_mat               ; Q
    mov rbx, rdi
    mov [at_q], rbx
    mov [at_k], r14
    mov [at_v], r15

    mov rax, [rbx+8]           ; Dq
    cmp rax, [r14+8]           ; Dk
    jne .dim
    mov rax, [r14]             ; Bk
    cmp rax, [r15]             ; Bv
    jne .dim
    mov rax, [rbx]
    mov [at_t], rax            ; T = rows(q)
    ; v0.7.0.3: B — число КЛЮЧЕЙ, а не число запросов. Раньше сюда писали
    ; rows(q), поэтому при T != B (KV-кэш, T=1, B=8192) attn() читал
    ; только первую строку K/V и молча давал неверный результат.
    mov rax, [r14]
    mov [at_b], rax            ; B = rows(k) = rows(v)
    cmp qword [at_blim], 0
    jl .b_ok
    mov rax, [at_blim]
    cmp rax, [at_b]
    jg .argc_bad
    mov [at_b], rax            ; 4-й аргумент сужает видимую часть кэша
.b_ok:
    mov rax, [rbx+8]
    mov [at_d], rax            ; D
    mov rax, [r15+8]
    mov [at_dv], rax           ; Dv
    test rax, rax
    jz .dim
    cmp qword [at_d], 0
    je .dim
    cmp qword [at_b], 0
    je .dim

    ; scale = 1 / sqrt(D)
    cvtsi2sd xmm0, qword [at_d]
    sqrtsd xmm0, xmm0
    movsd xmm1, [c_1]
    divsd xmm1, xmm0
    movsd [at_scale], xmm1

    mov rdi, [at_t]
    mov rsi, [at_dv]
    call mkmatrix
    mov r13, rax               ; O [T,Dv]
    mov [at_o], r13

    mov qword [at_i0], 0
.tile_loop:
    mov rax, [at_i0]
    cmp rax, [at_t]
    jge .all_done
    mov rax, [at_t]
    sub rax, [at_i0]
    cmp rax, ATTN_TILE
    jle .tile_rows_ok
    mov rax, ATTN_TILE
.tile_rows_ok:
    mov [at_row], rax
    mov rdi, [at_row]
    mov rsi, [at_b]
    call mkmatrix
    mov r12, rax               ; S [tile_rows,B]
    mov [at_s], r12

    mov rax, [at_i0]
    mov [at_i], rax
    add rax, [at_row]
    mov r8, rax                ; end index (не меняем в циклах)

.row_loop:
    mov rax, [at_i]
    imul rax, [at_d]
    mov [at_qrow], rax
    mov rax, [at_i]
    sub rax, [at_i0]
    imul rax, [at_b]
    mov [at_srow], rax
    mov rax, [at_i]
    imul rax, [at_dv]
    mov [at_orow], rax

    xor r11d, r11d             ; j
.score_j:
    cmp r11, [at_b]
    jge .score_done
    mov rax, r11
    imul rax, [at_d]
    mov [at_krow], rax
    xorps xmm1, xmm1           ; acc
    xor r9d, r9d               ; d
.score_d:
    cmp r9, [at_d]
    jge .score_d_done
    mov rax, [at_qrow]
    add rax, r9
    movsd xmm2, [rbx + rax*8 + 16]
    mov rax, [at_krow]
    add rax, r9
    mulsd xmm2, [r14 + rax*8 + 16]
    addsd xmm1, xmm2
    inc r9
    jmp .score_d
.score_d_done:
    mulsd xmm1, [at_scale]
    mov rax, [at_srow]
    add rax, r11
    movsd [r12 + rax*8 + 16], xmm1
    test r11, r11
    jnz .max_check
    movsd [at_max], xmm1
    jmp .max_next
.max_check:
    maxsd xmm1, [at_max]
    movsd [at_max], xmm1
.max_next:
    inc r11
    jmp .score_j
.score_done:

    movsd xmm0, [c_0]
    movsd [at_sum], xmm0
    xor r11d, r11d
.exp_j:
    cmp r11, [at_b]
    jge .exp_done
    mov rax, [at_srow]
    add rax, r11
    movsd xmm0, [r12 + rax*8 + 16]
    subsd xmm0, [at_max]
    call exp_d                 ; портит rax/rdx/r10/xmm1..xmm3
    movsd xmm4, xmm0
    mov rax, [at_srow]
    add rax, r11
    movsd [r12 + rax*8 + 16], xmm4
    addsd xmm4, [at_sum]
    movsd [at_sum], xmm4
    inc r11
    jmp .exp_j
.exp_done:

    xor r11d, r11d
.norm_j:
    cmp r11, [at_b]
    jge .norm_done
    mov rax, [at_srow]
    add rax, r11
    movsd xmm0, [r12 + rax*8 + 16]
    divsd xmm0, [at_sum]
    movsd [r12 + rax*8 + 16], xmm0
    inc r11
    jmp .norm_j
.norm_done:

    xor r9d, r9d               ; d_v
.out_d:
    cmp r9, [at_dv]
    jge .out_d_done
    xorps xmm1, xmm1
    xor r11d, r11d
.out_j:
    cmp r11, [at_b]
    jge .out_j_done
    mov rax, [at_srow]
    add rax, r11
    movsd xmm2, [r12 + rax*8 + 16]
    mov rax, r11
    imul rax, [at_dv]
    add rax, r9
    mulsd xmm2, [r15 + rax*8 + 16]
    addsd xmm1, xmm2
    inc r11
    jmp .out_j
.out_j_done:
    mov rax, [at_orow]
    add rax, r9
    movsd [r13 + rax*8 + 16], xmm1
    inc r9
    jmp .out_d
.out_d_done:

    inc qword [at_i]
    mov rax, [at_i]
    cmp rax, r8
    jl .row_loop

    mov rdi, r12
    call attn_release
    mov rax, [at_i0]
    add rax, [at_row]
    mov [at_i0], rax
    jmp .tile_loop

.all_done:
    mov rdi, r13
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.argc_bad:
    mov rdi, e_args
    mov rsi, e_args_len
    call die_lin
.dim:
    mov rdi, e_dimmm
    mov rsi, e_dimmm_len
    call die_lin

; =====================================================================
;  v0.7.0.7: attn_tiled(q, k, v, mask, sc) — тайловая attention ДЛЯ
;  ОБУЧЕНИЯ с tape-узлом (op=16). q: T×D, k: B×D, v: B×Dv, mask: T×B
;  (0 = разрешено, большое отрицательное = запрещено; .nr-сторона
;  строит один раз на конфигурацию), sc — масштаб (double, 1/sqrt(D)).
;  out: T×Dv. Forward-память O(ATTN_TILE·B) (буфер S_t на тайл).
;  Backward (.op_attn): плотный пересчёт A/dA/dS из входов узла
;  (q/k/v/mask/sc в массивах atn_* по позиции ленты).
;  Режим B (kv_stride): B=(R+1)·W кольцо, запросы текущего чанка T=W;
;  mask: первые R·W колонок — 0 (свободная история), последние W —
;  каузальные (запрос i видит ключ j <= R·W+i). T×T-масок нет.
; =====================================================================
b_attn_tiled:
    ARITY 5
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_num               ; sc (верх стека — последний аргумент)
    movsd [at_fwd_sc], xmm0
    call pop_mat               ; mask
    mov [at_fwd_mask], rdi
    call pop_mat               ; V
    mov r15, rdi
    call pop_mat               ; K
    mov r14, rdi
    call pop_mat               ; Q
    mov rbx, rdi

    mov rax, [rbx+8]           ; Dq
    cmp rax, [r14+8]           ; Dk
    jne .at_dim
    mov rax, [r14]             ; Bk
    cmp rax, [r15]             ; Bv
    jne .at_dim
    mov rcx, [at_fwd_mask]
    mov rax, [rbx]             ; T
    cmp rax, [rcx]             ; rows(mask) == T
    jne .at_dim
    mov rax, [r14]             ; B
    cmp rax, [rcx+8]           ; cols(mask) == B
    jne .at_dim

    mov rax, [rbx]
    mov [at_t], rax            ; T
    mov rax, [r14]
    mov [at_b], rax            ; B
    mov rax, [rbx+8]
    mov [at_d], rax            ; D
    mov rax, [r15+8]
    mov [at_dv], rax           ; Dv
    test rax, rax
    jz .at_dim
    cmp qword [at_d], 0
    je .at_dim
    cmp qword [at_b], 0
    je .at_dim

    ; входы узла по позиции ленты (backward читает atn_*[pos])
    mov rax, [tape_n]
    lea rcx, [atn_q]
    mov [rcx + rax*8], rbx
    lea rcx, [atn_k]
    mov [rcx + rax*8], r14
    lea rcx, [atn_v]
    mov [rcx + rax*8], r15
    lea rcx, [atn_mask]
    mov rdx, [at_fwd_mask]
    mov [rcx + rax*8], rdx
    lea rcx, [atn_sc]
    mov rdx, [at_fwd_sc]       ; биты double
    mov [rcx + rax*8], rdx

    mov rdi, [at_t]
    mov rsi, [at_dv]
    call mkmatrix
    mov r13, rax               ; O [T,Dv]
    mov [at_o], r13

    mov qword [at_i0], 0
.at_tile_loop:
    mov rax, [at_i0]
    cmp rax, [at_t]
    jge .at_all_done
    mov rax, [at_t]
    sub rax, [at_i0]
    cmp rax, ATTN_TILE
    jle .at_tile_rows_ok
    mov rax, ATTN_TILE
.at_tile_rows_ok:
    mov [at_row], rax
    mov rdi, [at_row]
    mov rsi, [at_b]
    call mkmatrix
    mov r12, rax               ; S [tile_rows,B]
    mov [at_s], r12
    mov rax, [at_i0]
    mov [at_i], rax
    add rax, [at_row]
    mov r8, rax                ; конец тайла

.at_row_loop:
    mov rax, [at_i]
    imul rax, [at_d]
    mov [at_qrow], rax
    mov rax, [at_i]
    sub rax, [at_i0]
    imul rax, [at_b]
    mov [at_srow], rax
    mov rax, [at_i]
    imul rax, [at_dv]
    mov [at_orow], rax
    mov rax, [at_i]
    imul rax, [at_b]
    mov [at_mrow], rax         ; база строки mask (T×B)

    xor r11d, r11d             ; j — ключ
.at_score_j:
    cmp r11, [at_b]
    jge .at_score_done
    mov rax, r11
    imul rax, [at_d]
    mov [at_krow], rax
    xorps xmm1, xmm1           ; acc
    xor r9d, r9d               ; d
.at_score_d:
    cmp r9, [at_d]
    jge .at_score_d_done
    mov rax, [at_qrow]
    add rax, r9
    movsd xmm2, [rbx + rax*8 + 16]
    mov rax, [at_krow]
    add rax, r9
    mulsd xmm2, [r14 + rax*8 + 16]
    addsd xmm1, xmm2
    inc r9
    jmp .at_score_d
.at_score_d_done:
    mulsd xmm1, [at_fwd_sc]    ; × sc
    mov rcx, [at_fwd_mask]     ; + mask[i,j]
    mov rax, [at_mrow]
    add rax, r11
    movsd xmm3, [rcx + rax*8 + 16]
    addsd xmm1, xmm3
    mov rax, [at_srow]
    add rax, r11
    movsd [r12 + rax*8 + 16], xmm1
    test r11, r11
    jnz .at_max_check
    movsd [at_max], xmm1
    jmp .at_max_next
.at_max_check:
    maxsd xmm1, [at_max]
    movsd [at_max], xmm1
.at_max_next:
    inc r11
    jmp .at_score_j
.at_score_done:

    movsd xmm0, [c_0]
    movsd [at_sum], xmm0
    xor r11d, r11d
.at_exp_j:
    cmp r11, [at_b]
    jge .at_exp_done
    mov rax, [at_srow]
    add rax, r11
    movsd xmm0, [r12 + rax*8 + 16]
    subsd xmm0, [at_max]
    call exp_d                 ; портит rax/rdx/r10/xmm1..xmm3
    movsd xmm4, xmm0
    mov rax, [at_srow]
    add rax, r11
    movsd [r12 + rax*8 + 16], xmm4
    addsd xmm4, [at_sum]
    movsd [at_sum], xmm4
    inc r11
    jmp .at_exp_j
.at_exp_done:

    xor r11d, r11d
.at_norm_j:
    cmp r11, [at_b]
    jge .at_norm_done
    mov rax, [at_srow]
    add rax, r11
    movsd xmm0, [r12 + rax*8 + 16]
    divsd xmm0, [at_sum]
    movsd [r12 + rax*8 + 16], xmm0
    inc r11
    jmp .at_norm_j
.at_norm_done:

    xor r9d, r9d               ; d_v
.at_out_d:
    cmp r9, [at_dv]
    jge .at_out_d_done
    xorps xmm1, xmm1
    xor r11d, r11d
.at_out_j:
    cmp r11, [at_b]
    jge .at_out_j_done
    mov rax, [at_srow]
    add rax, r11
    movsd xmm2, [r12 + rax*8 + 16]
    mov rax, r11
    imul rax, [at_dv]
    add rax, r9
    mulsd xmm2, [r15 + rax*8 + 16]
    addsd xmm1, xmm2
    inc r11
    jmp .at_out_j
.at_out_j_done:
    mov rax, [at_orow]
    add rax, r9
    movsd [r13 + rax*8 + 16], xmm1
    inc r9
    jmp .at_out_d
.at_out_d_done:

    inc qword [at_i]
    mov rax, [at_i]
    cmp rax, r8
    jl .at_row_loop

    mov rdi, r12
    call attn_release
    mov rax, [at_i0]
    add rax, [at_row]
    mov [at_i0], rax
    jmp .at_tile_loop

.at_all_done:
    mov rdi, 16                ; op=attn_tiled
    mov rsi, rbx               ; in1 = q
    mov rdx, r14               ; in2 = k
    mov rcx, r13               ; out
    xor r8d, r8d               ; aux
    call tape_record
    mov rdi, r13
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.at_dim:
    mov rdi, e_dimmm
    mov rsi, e_dimmm_len
    call die_lin

; =====================================================================
;  v0.7.0.8: attn_causal_tiled(q, k, v, sc) -> T×Dv — causal-native
;  tiled attention ДЛЯ ОБУЧЕНИЯ (tape-узел op=17, маска НЕ материализуется).
;  q: T×D, k: B×D, v: B×Dv. Каузальность j<=i имплицитна: restart-схема
;  curriculum = plain causal; mode-B кольцо (R+1)·W=T ≡ plain causal
;  (plan/02 §2.4). Forward тайлами ATTN_TILE строк, Q·Kᵀ через b_matmul
;  (AVX2, tape_on=0 внутри — лишних tape-узлов нет); память O(ATTN_TILE·B).
;  Backward (.op_attn_causal): flash-пересчёт из q/k/v/mask-нет, dQ/dK/dV
;  в плотные буферы T×D / B×D / B×Dv, временные тайл-матрицы в пул mfree.
; =====================================================================
b_attn_causal_tiled:
    ARITY 4
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_num               ; sc (верх стека — последний аргумент)
    movsd [at_fwd_sc], xmm0
    call pop_mat               ; V
    mov r15, rdi
    call pop_mat               ; K
    mov r14, rdi
    call pop_mat               ; Q
    mov rbx, rdi               ; Q

    ; --- размерности ---
    mov rax, [rbx+8]
    cmp rax, [r14+8]           ; cols(q) == cols(k)
    jne .act_dim
    mov rax, [r14]
    cmp rax, [r15]             ; rows(k) == rows(v)
    jne .act_dim
    mov rax, [r15+8]
    test rax, rax              ; Dv > 0
    jz .act_dim
    cmp qword [rbx+8], 0       ; D > 0
    je .act_dim
    cmp qword [r14], 0         ; B > 0
    je .act_dim

    mov rax, [rbx]
    mov [at_t], rax            ; T
    mov rax, [r14]
    mov [at_b], rax            ; B
    mov rax, [rbx+8]
    mov [at_d], rax            ; D
    mov rax, [r15+8]
    mov [at_dv], rax           ; Dv

    ; --- входы узла по позиции ленты (backward читает atn_*[pos]) ---
    mov rax, [tape_n]
    lea rcx, [atn_q]
    mov [rcx + rax*8], rbx
    lea rcx, [atn_k]
    mov [rcx + rax*8], r14
    lea rcx, [atn_v]
    mov [rcx + rax*8], r15
    lea rcx, [atn_sc]
    mov rdx, [at_fwd_sc]       ; биты double
    mov [rcx + rax*8], rdx

    mov rdi, [at_t]
    mov rsi, [at_dv]
    call mkmatrix
    mov r13, rax               ; O [T,Dv] (нулевая)
    mov [at_o], r13

    ; --- внутренняя математика при tape_on=0 (без tape-узлов) ---
    mov rax, [tape_on]
    push rax
    mov qword [tape_on], 0

    ; KT = transpose(K)  [D×B] — один раз
    lea rdi, [b_transpose]
    mov rsi, r14
    call ag_un
    mov [act_KT], rax

    mov qword [at_i0], 0
.actf_tile_loop:
    mov rax, [at_i0]
    cmp rax, [at_t]
    jge .actf_all_done
    mov rax, [at_t]
    sub rax, [at_i0]
    cmp rax, ATTN_TILE
    jle .actf_tr_ok
    mov rax, ATTN_TILE
.actf_tr_ok:
    mov [at_row], rax          ; tr

    ; Qt = q[i0..i0+tr)  [tr×D]
    mov rdi, [at_row]
    mov rsi, [at_d]
    call mkmatrix
    mov [act_Qt], rax
    xor r12d, r12d             ; r — строка тайла
.actf_qcp:
    cmp r12, [at_row]
    jge .actf_qcp_done
    mov rax, [at_i0]
    add rax, r12
    imul rax, [at_d]
    shl rax, 3
    mov rsi, rbx
    add rsi, rax
    add rsi, 16
    mov rax, r12
    imul rax, [at_d]
    shl rax, 3
    mov rdi, [act_Qt]
    add rdi, rax
    add rdi, 16
    mov rcx, [at_d]
    rep movsq
    inc r12
    jmp .actf_qcp
.actf_qcp_done:

    ; S_t = Qt · KT  [tr×B]
    mov rdi, [act_Qt]
    mov rsi, [act_KT]
    call ag_mm
    mov [at_s], rax            ; S_t

    ; S_t *= sc (построчно-элементно)
    movsd xmm0, [at_fwd_sc]
    mov r12, [at_s]
    mov rax, [at_row]
    imul rax, [at_b]
    shl rax, 3
    mov [act_n], rax
    xor r10d, r10d
.actf_scale:
    cmp r10, [act_n]
    jge .actf_scale_done
    movsd xmm1, [r12 + r10 + 16]
    mulsd xmm1, xmm0
    movsd [r12 + r10 + 16], xmm1
    add r10, 8
    jmp .actf_scale
.actf_scale_done:

    ; каузальная маска: j > i0+r → -1e9
    mov r10, [at_s]
    mov eax, -1000000000
    cvtsi2sd xmm7, eax
    xor r12d, r12d
.actf_mask_r:
    cmp r12, [at_row]
    jge .actf_mask_done
    mov rax, [at_i0]
    add rax, r12               ; gr
    lea rcx, [rax + 1]         ; j0 = gr+1
.actf_mask_j:
    cmp rcx, [at_b]
    jge .actf_mask_r_done
    mov rdx, r12
    imul rdx, [at_b]
    add rdx, rcx
    shl rdx, 3
    movsd [r10 + rdx + 16], xmm7
    inc rcx
    jmp .actf_mask_j
.actf_mask_r_done:
    inc r12
    jmp .actf_mask_r
.actf_mask_done:

    ; A_t = softmax(S_t)  [tr×B] — новая матрица; S_t освобождаем
    lea rdi, [b_softmax]
    mov rsi, [at_s]
    call ag_un
    mov [act_At], rax
    mov rdi, [at_s]
    call attn_release

    ; O_t = A_t · V  [tr×Dv]
    mov rdi, [act_At]
    mov rsi, r15               ; V
    call ag_mm
    mov [act_Ot], rax

    ; копирование O_t → O[i0..i0+tr)
    xor r12d, r12d
.actf_ocp:
    cmp r12, [at_row]
    jge .actf_ocp_done
    mov rax, [at_i0]
    add rax, r12
    imul rax, [at_dv]
    shl rax, 3
    mov rdi, r13
    add rdi, rax
    add rdi, 16
    mov rax, r12
    imul rax, [at_dv]
    shl rax, 3
    mov rsi, [act_Ot]
    add rsi, rax
    add rsi, 16
    mov rcx, [at_dv]
    rep movsq
    inc r12
    jmp .actf_ocp
.actf_ocp_done:

    ; освободить A_t, O_t, Qt
    mov rdi, [act_At]
    call attn_release
    mov rdi, [act_Ot]
    call attn_release
    mov rdi, [act_Qt]
    call attn_release

    mov rdi, [at_i0]
    add rdi, [at_row]
    mov [at_i0], rdi
    jmp .actf_tile_loop

.actf_all_done:
    mov rdi, [act_KT]
    call attn_release

    ; --- восстановить tape_on и записать узел op=17 ---
    pop rax
    mov [tape_on], rax
    mov rdi, 17                ; op=attn_causal_tiled
    mov rsi, rbx               ; in1 = q
    mov rdx, r14               ; in2 = k
    mov rcx, r13               ; out = O
    xor r8d, r8d               ; aux
    call tape_record
    mov rdi, r13
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.act_dim:
    mov rdi, e_dimmm
    mov rsi, e_dimmm_len
    call die_lin

; =====================================================================
;  v0.7 long-context: matcap() -> MAXMATELEM (allowing runtime to query limit)
; =====================================================================
b_matcap:
    ARITY 0
    mov rax, MAXMATELEM
    cvtsi2sd xmm0, rax
    call push_num
    ret

; =====================================================================
;  v0.7 long-context: gpumatmul(a, b) — тот же контракт, что matmul(a,b),
;  но результат считает opt-in CUDA-демон F4.3 (127.0.0.1:19777).
;  Реализован как нативный builtin: save→exec(client)→load без интерпретации.
;  Требует: make gpu-daemon gpu-client и запущенный gpu_matmul_daemon.
; =====================================================================
b_gpumatmul:
    ARITY 2
    push rbx
    push r12
    push r13
    call pop_mat               ; B
    mov rbx, rdi
    call pop_mat               ; A
    mov r12, rdi
    mov rax, [r12+8]
    cmp rax, [rbx]
    jne .dim

    mov rdi, r12
    call push_mat
    lea rdi, [gpu_path_a]
    mov rsi, gpu_path_a_len
    call str_new
    mov rdi, rax
    call push_str
    mov qword [cb_argc], 2
    call b_save
    call pop_num               ; отбросить return save()

    mov rdi, rbx
    call push_mat
    lea rdi, [gpu_path_b]
    mov rsi, gpu_path_b_len
    call str_new
    mov rdi, rax
    call push_str
    mov qword [cb_argc], 2
    call b_save
    call pop_num

    lea rdi, [gpu_cmd]
    mov rsi, gpu_cmd_len
    call str_new
    mov rdi, rax
    call push_str
    mov qword [cb_argc], 1
    call b_exec
    call pop_num               ; xmm0 = rc клиента
    ucomisd xmm0, [c_0]
    jne .gpu_fail

    lea rdi, [gpu_path_c]
    mov rsi, gpu_path_c_len
    call str_new
    mov rdi, rax
    call push_str
    mov qword [cb_argc], 1
    call b_load               ; оставляет готовую матрицу на стеке значений
    ; v0.7.0.0+f32: GPU-вариант matmul должен участвовать в autograd.
    ; Записываем тот же узел op=1 (in1=A, in2=B, out=C), что и b_matmul,
    ; иначе backward не знает о GPU-проходе и градиенты остаются нулевыми.
    call pop_val              ; rdx = C
    mov r13, rdx
    mov rdi, 1
    mov rsi, r12
    mov rdx, rbx
    mov rcx, r13
    xor r8d, r8d
    call tape_record
    mov rdi, r13
    call push_mat
    pop r13
    pop r12
    pop rbx
    ret
.dim:
    mov rdi, e_dimmm
    mov rsi, e_dimmm_len
    call die_lin
.gpu_fail:
    mov rdi, e_gpufail
    mov rsi, e_gpufail_len
    call die_lin

; =====================================================================
;  v0.4 G3: ln_d(xmm0) -> xmm0 = ln(x), x>0
;  ln(x) = e*ln2 + 2*(u + u^3/3 + ...), m=x/2^e in [1,2), u=(m-1)/(m+1)
; =====================================================================
ln_d:
    push rbx
    xorps xmm4, xmm4
    ucomisd xmm0, xmm4
    jbe .nonpos
    xor ebx, ebx
    movsd xmm2, [c_2]
.hi:
    ucomisd xmm0, xmm2
    jb .lo
    divsd xmm0, xmm2
    inc ebx
    jmp .hi
.lo:
    ucomisd xmm0, [c_1]
    jae .norm
    mulsd xmm0, xmm2
    dec ebx
    jmp .lo
.norm:
    movsd xmm1, xmm0
    subsd xmm1, [c_1]
    movsd xmm3, xmm0
    addsd xmm3, [c_1]
    divsd xmm1, xmm3           ; u
    movsd xmm3, xmm1
    mulsd xmm3, xmm3           ; u^2
    movsd xmm4, [lc21]
    mulsd xmm4, xmm3
    addsd xmm4, [lc19]
    mulsd xmm4, xmm3
    addsd xmm4, [lc17]
    mulsd xmm4, xmm3
    addsd xmm4, [lc15]
    mulsd xmm4, xmm3
    addsd xmm4, [lc13]
    mulsd xmm4, xmm3
    addsd xmm4, [lc11]
    mulsd xmm4, xmm3
    addsd xmm4, [lc9]
    mulsd xmm4, xmm3
    addsd xmm4, [lc7]
    mulsd xmm4, xmm3
    addsd xmm4, [lc5]
    mulsd xmm4, xmm3
    addsd xmm4, [lc3]
    mulsd xmm4, xmm3
    addsd xmm4, [c_1]
    mulsd xmm1, xmm4
    addsd xmm1, xmm1
    cvtsi2sd xmm0, ebx
    mulsd xmm0, [c_ln2]
    addsd xmm0, xmm1
    pop rbx
    ret
.nonpos:
    movsd xmm0, [c_mbig]
    pop rbx
    ret

; =====================================================================
;  v0.4 G3: crossentropy(p, y) — среднее по строкам от -sum(y*ln(p))
;  p, y — матрицы одной формы (обычно p = softmax(logits), y — one-hot)
; =====================================================================
b_crossentropy:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_mat               ; y
    mov r12, rdi
    call pop_mat               ; p
    mov rbx, rdi
    mov rax, [rbx]
    cmp rax, [r12]
    jne .dim
    mov rax, [rbx+8]
    cmp rax, [r12+8]
    jne .dim
    mov edi, 1
    mov esi, 1
    call mkmatrix
    mov r13, rax
    mov rcx, [rbx]
    imul rcx, [rbx+8]
    test rcx, rcx
    jz .rec
    movsd xmm0, [c_0]
    movsd [ce_sum], xmm0
    lea r14, [rbx+16]
    lea r15, [r12+16]
.l:
    movsd xmm0, [r14]
    call ln_d
    mulsd xmm0, [r15]
    addsd xmm0, [ce_sum]
    movsd [ce_sum], xmm0
    add r14, 8
    add r15, 8
    dec rcx
    jnz .l
    movsd xmm0, [ce_sum]
    mulsd xmm0, [c_m1]
    mov rcx, [rbx]
    cvtsi2sd xmm1, rcx
    divsd xmm0, xmm1
    movsd [r13+16], xmm0
.rec:
    mov rdi, 11
    mov rsi, rbx
    mov rdx, r12
    mov rcx, r13
    xor r8d, r8d
    call tape_record
    mov rdi, r13
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.dim:
    mov rdi, e_dimew
    mov rsi, e_dimew_len
    call die_lin

; =====================================================================
;  v0.8: masked_crossentropy(p, y, mask)
;  p/y — r×c, mask — r×1 (1 = учить, 0 = паддинг).
;  L = -sum(mask_i * y_ij * ln(p_ij)) / sum(mask_i).
;  Строки с mask=0 не участвуют ни в loss, ни в градиенте — в отличие от
;  crossentropy с нулевыми строками Y, где softmax всё равно даёт градиент.
; =====================================================================
b_masked_crossentropy:
    ARITY 3
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_mat               ; mask
    mov r13, rdi
    call pop_mat               ; y
    mov r12, rdi
    call pop_mat               ; p
    mov rbx, rdi
    mov rax, [rbx]
    cmp rax, [r12]
    jne .mcdim
    mov rax, [rbx+8]
    cmp rax, [r12+8]
    jne .mcdim
    mov rax, [rbx]
    cmp rax, [r13]
    jne .mcdim
    cmp qword [r13+8], 1
    jne .mcdim
    mov edi, 1
    mov esi, 1
    call mkmatrix
    mov r14, rax
    ; счётчик валидных строк
    movsd xmm0, [c_0]
    movsd [mce_count], xmm0
    mov rcx, [r13]
    lea r10, [r13+16]
.mccount:
    test rcx, rcx
    jz .mccount_done
    addsd xmm0, [r10]
    add r10, 8
    dec rcx
    jnz .mccount
.mccount_done:
    movsd [mce_count], xmm0
    movsd xmm0, [c_0]
    movsd [ce_sum], xmm0
    xor rcx, rcx               ; номер строки
.mcrow:
    cmp rcx, [rbx]
    jge .mcrec
    movsd xmm6, [r13+16+rcx*8]
    ucomisd xmm6, [c_0]
    jbe .mcnextrow
    mov rax, rcx
    imul rax, [rbx+8]
    lea r10, [rbx+16+rax*8]    ; p
    lea r11, [r12+16+rax*8]    ; y
    mov r9, [rbx+8]
    movsd xmm7, [c_0]          ; сумма по строке (ln_d портит xmm0..xmm4)
.mccol:
    test r9, r9
    jz .mcrowdone
    movsd xmm0, [r10]
    call ln_d
    mulsd xmm0, [r11]
    addsd xmm7, xmm0
    add r10, 8
    add r11, 8
    dec r9
    jnz .mccol
.mcrowdone:
    mulsd xmm7, xmm6
    addsd xmm7, [ce_sum]
    movsd [ce_sum], xmm7
.mcnextrow:
    inc rcx
    jmp .mcrow
.mcrec:
    movsd xmm0, [ce_sum]
    mulsd xmm0, [c_m1]
    movsd xmm1, [mce_count]
    ucomisd xmm1, [c_0]
    jbe .mczero
    divsd xmm0, xmm1
    jmp .mcstore
.mczero:
    xorps xmm0, xmm0
.mcstore:
    movsd [r14+16], xmm0
    mov rdi, 14
    mov rsi, rbx
    mov rdx, r12
    mov rcx, r14
    mov r8, r13
    call tape_record
    mov rdi, r14
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.mcdim:
    mov rdi, e_dimew
    mov rsi, e_dimew_len
    call die_lin

; =====================================================================
;  save(m, "path") — записать матрицу в файл весов (NRW1)
;  Формат: "NRW1" | rows:u64 | cols:u64 | data[rows*cols]:f64
; =====================================================================
b_save:
    ARITY 2
    push rbx
    push r12
    push r13
    call pop_val               ; путь (строка)
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; {len, bytes..., 0}
    call pop_mat
    mov rbx, rdi
    lea rdi, [r12+8]
    mov esi, 0x241             ; O_WRONLY|O_CREAT|O_TRUNC
    mov edx, 420               ; 0644
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .openfail
    mov r13d, eax
    mov edi, r13d
    lea rsi, [nrw_magic]
    mov edx, 4
    mov rax, SYS_WRITE
    syscall
    mov edi, r13d
    mov rsi, rbx
    mov edx, 8
    mov rax, SYS_WRITE
    syscall
    mov edi, r13d
    lea rsi, [rbx+8]
    mov edx, 8
    mov rax, SYS_WRITE
    syscall
    mov rdx, [rbx]
    imul rdx, [rbx+8]
    shl rdx, 3
    mov edi, r13d
    lea rsi, [rbx+16]
    call write_full
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
    movsd xmm0, [c_1]
    call push_num
    pop r13
    pop r12
    pop rbx
    ret
.openfail:
    mov rdi, e_badpath
    mov rsi, e_badpath_len
    call die_lin
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  load("path") — прочитать матрицу из файла весов (NRW1)
; =====================================================================
b_load:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    lea rdi, [r12+8]
    xor esi, esi               ; O_RDONLY
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .openfail
    mov r13d, eax
    mov edi, r13d
    lea rsi, [statbuf]
    mov rax, SYS_FSTAT
    syscall
    test rax, rax
    js .closebad
    mov r14, [statbuf+48]      ; st_size
    cmp r14, 20
    jl .closebad
    mov edi, r13d
    lea rsi, [iobuf]
    mov edx, 20
    call read_full
    cmp rax, 20
    jne .closebad
    cmp dword [iobuf], 'NRW1'
    jne .closebad
    mov rdi, [iobuf+4]         ; rows
    mov rsi, [iobuf+12]        ; cols
    ; размер файла должен ТОЧНО совпадать: rows*cols*8+20
    mov rax, rdi
    imul rax, rsi
    shl rax, 3
    add rax, 20
    cmp rax, r14
    jne .closebad
    call mkmatrix
    mov rbx, rax
    ; данные читаем прямо в матрицу, полным циклом (без лимита 1 МБ)
    mov rdx, [rbx]
    imul rdx, [rbx+8]
    shl rdx, 3
    mov edi, r13d
    lea rsi, [rbx+16]
    call read_full
    mov r15, [rbx]
    imul r15, [rbx+8]
    shl r15, 3
    cmp rax, r15
    jne .closebad
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
    mov rdi, rbx
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.closebad:
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
    jmp .badfmt
.openfail:
    mov rdi, e_badpath
    mov rsi, e_badpath_len
    call die_lin
.badfmt:
    mov rdi, e_badfmt
    mov rsi, e_badfmt_len
    call die_lin
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  seed(n) — детерминированное зерно ГПСЧ (0 -> фиксированное)
; =====================================================================
b_seed:
    ARITY 1
    call pop_num
    cvttsd2si rax, xmm0
    test rax, rax
    jnz .ok
    mov rax, 88172645463325252
.ok:
    mov [rndstate], rax
    movsd xmm0, [c_0]
    call push_num
    ret

; =====================================================================
;  exec("команда") — выполнить через /bin/sh -c, вернуть код выхода
; =====================================================================
b_exec:
    ARITY 1
    push rbx
    push r12
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    lea rax, [sh_path]
    mov [argv_box], rax
    lea rax, [sh_c]
    mov [argv_box+8], rax
    lea rax, [r12+8]
    mov [argv_box+16], rax
    mov qword [argv_box+24], 0
    mov rax, SYS_FORK
    syscall
    test rax, rax
    js .fail
    jz .child
    mov rdi, rax
    lea rsi, [wait_status]
    xor edx, edx
    xor r10d, r10d
    mov rax, SYS_WAIT4
    syscall
    mov rax, [wait_status]
    shr rax, 8
    and rax, 0xff
    cvtsi2sd xmm0, rax
    call push_num
    pop r12
    pop rbx
    ret
.child:
    lea rdi, [sh_path]
    lea rsi, [argv_box]
    mov rdx, [envp_ptr]
    mov rax, SYS_EXECVE
    syscall
    mov rax, SYS_EXIT
    mov edi, 127
    syscall
.fail:
    mov rdi, e_execfail
    mov rsi, e_execfail_len
    call die_lin
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  readfile(path) -> матрица байтов n×1 (для компилятора/данных)
; =====================================================================
b_readfile:
    ARITY 1
    push rbx
    push r12
    push r13
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    lea rdi, [r12+8]
    xor esi, esi
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .fail
    mov r13d, eax
    mov edi, r13d
    lea rsi, [statbuf]
    mov rax, SYS_FSTAT
    syscall
    test rax, rax
    js .closefail
    mov rbx, [statbuf+48]      ; st_size
    test rbx, rbx
    jns .szok
    xor ebx, ebx
.szok:
    cmp rbx, FILEBUFSZ
    jbe .capok
    mov rbx, FILEBUFSZ
.capok:
    mov edi, r13d
    lea rsi, [iobuf]
    mov rdx, rbx
    mov rax, SYS_READ
    syscall
    test rax, rax
    jns .rdok
    xor eax, eax
.rdok:
    mov r12, rax               ; фактически прочитано
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
    mov rdi, r12
    mov esi, 1
    call mkmatrix
    mov r8, rax
    xor ecx, ecx
.expand:
    cmp rcx, r12
    jge .expdone
    movzx eax, byte [iobuf+rcx]
    cvtsi2sd xmm0, rax
    movsd [r8+rcx*8+16], xmm0
    inc rcx
    jmp .expand
.expdone:
    mov rdi, r8
    call push_mat
    pop r13
    pop r12
    pop rbx
    ret
.closefail:
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
.fail:
    xor edi, edi
    mov esi, 1
    call mkmatrix
    mov rdi, rax
    call push_mat
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
; =====================================================================
;  v0.6: текстовый ввод-вывод, разбор чисел, версия и язык
; =====================================================================

; tostr(x) -> строка с 6 знаками после точки
b_tostr:
    ARITY 1
    push rbx
    call pop_num
    lea rdi, [iobuf]
    mov esi, 6
    call fmt_double
    mov rsi, rax
    lea rdi, [iobuf]
    call str_new
    mov rdi, rax
    call push_str
    pop rbx
    ret

; itos(x) -> целое число строкой
b_itos:
    ARITY 1
    push rbx
    push r12
    call pop_num
    cvttsd2si rax, xmm0
    xor r12d, r12d             ; знак
    test rax, rax
    jns .pos
    mov r12d, 1
    neg rax
.pos:
    lea rdi, [iobuf]
    test r12d, r12d
    jz .digits
    mov byte [iobuf], '-'
    lea rdi, [iobuf+1]
.digits:
    xor esi, esi
    call dec_put
    mov rsi, rax
    test r12d, r12d
    jz .mk
    inc rsi
.mk:
    lea rdi, [iobuf]
    call str_new
    mov rdi, rax
    call push_str
    pop r12
    pop rbx
    ret

; chr(code) -> строка из одного символа (UTF-8); вне 0..0x10FFFF — пустая
b_chr:
    ARITY 1
    push rbx
    push r12
    push r13
    call pop_num
    cvttsd2si rbx, xmm0
    test rbx, rbx
    js .empty
    cmp rbx, 0x10FFFF
    ja .empty
    cmp rbx, 0xD800
    jb .enc
    cmp rbx, 0xDFFF
    jbe .empty
.enc:
    lea r12, [iobuf]
    cmp rbx, 0x7F
    ja .two
    mov [r12], bl
    mov r13, 1
    jmp .make
.two:
    cmp rbx, 0x7FF
    ja .three
    mov rax, rbx
    shr rax, 6
    or al, 0xC0
    mov [r12], al
    mov rax, rbx
    and al, 0x3F
    or al, 0x80
    mov [r12+1], al
    mov r13, 2
    jmp .make
.three:
    cmp rbx, 0xFFFF
    ja .four
    mov rax, rbx
    shr rax, 12
    or al, 0xE0
    mov [r12], al
    mov rax, rbx
    shr rax, 6
    and al, 0x3F
    or al, 0x80
    mov [r12+1], al
    mov rax, rbx
    and al, 0x3F
    or al, 0x80
    mov [r12+2], al
    mov r13, 3
    jmp .make
.four:
    mov rax, rbx
    shr rax, 18
    or al, 0xF0
    mov [r12], al
    mov rax, rbx
    shr rax, 12
    and al, 0x3F
    or al, 0x80
    mov [r12+1], al
    mov rax, rbx
    shr rax, 6
    and al, 0x3F
    or al, 0x80
    mov [r12+2], al
    mov rax, rbx
    and al, 0x3F
    or al, 0x80
    mov [r12+3], al
    mov r13, 4
.make:
    lea rdi, [iobuf]
    mov rsi, r13
    call str_new
    mov rdi, rax
    call push_str
    pop r13
    pop r12
    pop rbx
    ret
.empty:
    lea rdi, [iobuf]
    xor esi, esi
    call str_new
    mov rdi, rax
    call push_str
    pop r13
    pop r12
    pop rbx
    ret

; read_text(path) -> строка (пустая при ошибке; максимум FILEBUFSZ-1 байт)
b_read_text:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; путь
    lea rdi, [r12+8]
    xor esi, esi
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .empty
    mov r13d, eax              ; fd
    mov edi, r13d
    lea rsi, [statbuf]
    mov rax, SYS_FSTAT
    syscall
    test rax, rax
    js .close_empty
    mov r14, [statbuf+48]      ; st_size
    test r14, r14
    jz .close_empty
    ; mmap временный буфер под весь файл (без лимита FILEBUFSZ = 1 МиБ).
    ; Раньше один SYS_READ в iobuf обрезал книжный корпус 4.16 МиБ до 1 МиБ.
    mov rax, SYS_MMAP
    xor rdi, rdi
    mov rsi, r14
    mov rdx, 3                 ; PROT_READ|PROT_WRITE
    mov r10, 0x22              ; MAP_PRIVATE|MAP_ANONYMOUS
    mov r8, -1
    xor r9d, r9d
    syscall
    cmp rax, -4095
    ja .close_empty
    mov r15, rax               ; buf
    xor rbx, rbx               ; total read
.readloop:
    cmp rbx, r14
    jge .readdone
    mov edi, r13d
    lea rsi, [r15+rbx]
    mov rdx, r14
    sub rdx, rbx
    mov rax, SYS_READ
    syscall
    test rax, rax
    jle .readdone
    add rbx, rax
    jmp .readloop
.readdone:
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
    mov rdi, r15
    mov rsi, rbx
    call str_new               ; копирует в строковую арену
    mov rdi, rax
    call push_str
    mov rdi, r15
    mov rsi, r14
    mov rax, SYS_MUNMAP
    syscall
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.close_empty:
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
.empty:
    xor edi, edi
    xor esi, esi
    call str_new
    mov rdi, rax
    call push_str
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; write_text(path, s) -> 1 | -1
b_write_text:
    ARITY 2
    push rbx
    push r12
    push r13
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r13, rdx               ; строка
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; путь
    lea rdi, [r12+8]
    mov esi, 0x241             ; O_WRONLY|O_CREAT|O_TRUNC
    mov edx, 420               ; 0644
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .fail
    mov r12d, eax
    mov edi, r12d
    lea rsi, [r13+8]
    mov rdx, [r13]
    call write_full
    mov edi, r12d
    mov rax, SYS_CLOSE
    syscall
    movsd xmm0, [c_1]
    call push_num
    jmp .done
.fail:
    movsd xmm0, [c_m1]
    call push_num
.done:
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; append_text(path, s) -> 1 | -1
b_append_text:
    ARITY 2
    push rbx
    push r12
    push r13
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r13, rdx
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    lea rdi, [r12+8]
    mov esi, 0x441             ; O_WRONLY|O_CREAT|O_APPEND
    mov edx, 420
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .fail
    mov r12d, eax
    mov edi, r12d
    lea rsi, [r13+8]
    mov rdx, [r13]
    call write_full
    mov edi, r12d
    mov rax, SYS_CLOSE
    syscall
    movsd xmm0, [c_1]
    call push_num
    jmp .done
.fail:
    movsd xmm0, [c_m1]
    call push_num
.done:
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; tonum(s) -> число (ведущие пробелы, знак, дробная часть, экспонента)
b_tonum:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    lea rdi, [rdx+8]
    mov rsi, [rdx]
    xor rcx, rcx
    xor r8d, r8d               ; отрицательное?
.skip:
    cmp rcx, rsi
    jge .zero
    movzx eax, byte [rdi+rcx]
    cmp al, ' '
    je .skipnext
    cmp al, 9
    je .skipnext
    cmp al, 10
    je .skipnext
    cmp al, 13
    je .skipnext
    jmp .sign
.skipnext:
    inc rcx
    jmp .skip
.sign:
    cmp al, '-'
    jne .plus
    mov r8d, 1
    inc rcx
    jmp .intstart
.plus:
    cmp al, '+'
    jne .intstart
    inc rcx
.intstart:
    movsd xmm1, [c_0]
    movsd xmm2, [c_10]
.intloop:
    cmp rcx, rsi
    jge .applysign
    movzx eax, byte [rdi+rcx]
    sub eax, '0'
    cmp eax, 9
    ja .afterint
    cvtsi2sd xmm3, eax
    mulsd xmm1, xmm2
    addsd xmm1, xmm3
    inc rcx
    jmp .intloop
.afterint:
    cmp byte [rdi+rcx], '.'
    jne .tryexp
    inc rcx
    movsd xmm4, [c_1]
.fracloop:
    cmp rcx, rsi
    jge .applysign
    movzx eax, byte [rdi+rcx]
    sub eax, '0'
    cmp eax, 9
    ja .tryexp
    divsd xmm4, xmm2
    cvtsi2sd xmm3, eax
    mulsd xmm3, xmm4
    addsd xmm1, xmm3
    inc rcx
    jmp .fracloop
.tryexp:
    cmp rcx, rsi
    jge .applysign
    movzx eax, byte [rdi+rcx]
    or al, 0x20
    cmp al, 'e'
    jne .applysign
    inc rcx
    xor r9d, r9d               ; exp отрицательная?
    cmp rcx, rsi
    jge .applysign
    movzx eax, byte [rdi+rcx]
    cmp al, '-'
    jne .expplus
    mov r9d, 1
    inc rcx
    jmp .expdigits
.expplus:
    cmp al, '+'
    jne .expdigits
    inc rcx
.expdigits:
    xor r10d, r10d
.exploop:
    cmp rcx, rsi
    jge .applyexp
    movzx eax, byte [rdi+rcx]
    sub eax, '0'
    cmp eax, 9
    ja .applyexp
    imul r10d, r10d, 10
    add r10d, eax
    inc rcx
    jmp .exploop
.applyexp:
    cmp r10d, 308
    jbe .expok
    mov r10d, 308
.expok:
    test r10d, r10d
    jz .applysign
    test r9d, r9d
    jnz .expneg
.expmul:
    mulsd xmm1, xmm2
    dec r10d
    jnz .expmul
    jmp .applysign
.expneg:
    divsd xmm1, xmm2
    dec r10d
    jnz .expneg
.applysign:
    test r8d, r8d
    jz .push
    mulsd xmm1, [c_m1]
.push:
    movsd xmm0, xmm1
    call push_num
    jmp .done
.zero:
    movsd xmm0, [c_0]
    call push_num
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; version() -> "0.6.0"
b_version:
    ARITY 0
    lea rdi, [s_version]
    mov rsi, s_version_len
    call str_new
    mov rdi, rax
    call push_str
    ret

; env_find(rdi=имя, rsi=длина) -> rax = значение | 0
env_find:
    mov r8, [envp_ptr]
    test r8, r8
    jz .none
.loop:
    mov r9, [r8]
    test r9, r9
    jz .none
    xor rcx, rcx
.cmp:
    cmp rcx, rsi
    jge .endname
    mov al, [rdi+rcx]
    cmp al, [r9+rcx]
    jne .next
    inc rcx
    jmp .cmp
.endname:
    cmp byte [r9+rcx], '='
    jne .next
    lea rax, [r9+rcx+1]
    ret
.next:
    add r8, 8
    jmp .loop
.none:
    xor eax, eax
    ret

; lang_from_ptr(rdi=значение env) -> rax=ptr, rdx=len
lang_from_ptr:
    movzx ecx, byte [rdi]
    or cl, 0x20
    cmp cl, 'e'
    je .en
    lea rax, [lang_ru]
    mov rdx, lang_ru_len
    ret
.en:
    lea rax, [lang_en]
    mov rdx, lang_en_len
    ret

; lang() -> "ru" | "en" (NEIRO_LANG, затем LANG; по умолчанию ru)
b_lang:
    ARITY 0
    push rbx
    lea rdi, [env_lang_name]
    mov rsi, env_lang_name_len
    call env_find
    test rax, rax
    jnz .have
    lea rdi, [env_lang2_name]
    mov rsi, env_lang2_name_len
    call env_find
    test rax, rax
    jz .default
.have:
    mov rdi, rax
    call lang_from_ptr
    jmp .mk
.default:
    lea rax, [lang_ru]
    mov rdx, lang_ru_len
.mk:
    mov rdi, rax
    mov rsi, rdx
    call str_new
    mov rdi, rax
    call push_str
    pop rbx
    ret

;  fopen(path) -> fd (число; -1 при ошибке)
; =====================================================================
b_fopen:
    ARITY 1
    push rbx
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    lea rdi, [rdx+8]
    mov esi, 0x241             ; O_WRONLY|O_CREAT|O_TRUNC
    mov edx, 420               ; 0644
    mov rax, SYS_OPEN
    syscall
    cvtsi2sd xmm0, rax
    call push_num
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  fputs(fd, str) -> 1
; =====================================================================
b_fputs:
    ARITY 2
    push rbx
    push r12
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    call pop_num
    cvttsd2si rbx, xmm0
    mov edi, ebx
    lea rsi, [r12+8]
    mov rdx, [r12]
    mov rax, SYS_WRITE
    syscall
    movsd xmm0, [c_1]
    call push_num
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  fputc(fd, code) -> 1
; =====================================================================
b_fputc:
    ARITY 2
    push rbx
    call pop_num
    cvttsd2si rax, xmm0
    mov [iobuf], al
    call pop_num
    cvttsd2si rdi, xmm0
    lea rsi, [iobuf]
    mov edx, 1
    mov rax, SYS_WRITE
    syscall
    movsd xmm0, [c_1]
    call push_num
    pop rbx
    ret

; =====================================================================
;  fputi(fd, n) -> 1  (целое десятичное)
; =====================================================================
b_fputi:
    ARITY 2
    push rbx
    push r12
    call pop_num
    cvttsd2si rbx, xmm0
    call pop_num
    cvttsd2si r12, xmm0
    test rbx, rbx
    jns .pos
    mov byte [iobuf], '-'
    mov edi, r12d
    lea rsi, [iobuf]
    mov edx, 1
    mov rax, SYS_WRITE
    syscall
    neg rbx
.pos:
    lea rdi, [iobuf]
    mov rax, rbx
    xor esi, esi
    call dec_put
    mov edx, eax
    mov edi, r12d
    lea rsi, [iobuf]
    mov rax, SYS_WRITE
    syscall
    movsd xmm0, [c_1]
    call push_num
    pop r12
    pop rbx
    ret

; =====================================================================
;  fputf(fd, x) -> 1  (6 знаков после точки)
; =====================================================================
b_fputf:
    ARITY 2
    push rbx
    push r12
    call pop_num
    lea rdi, [iobuf]
    mov esi, 6
    call fmt_double
    mov r12, rax
    call pop_num
    cvttsd2si rbx, xmm0
    mov edi, ebx
    lea rsi, [iobuf]
    mov rdx, r12
    mov rax, SYS_WRITE
    syscall
    movsd xmm0, [c_1]
    call push_num
    pop r12
    pop rbx
    ret

; =====================================================================
;  fclose(fd) -> 1
; =====================================================================
b_fclose:
    ARITY 1
    push rbx
    call pop_num
    cvttsd2si rdi, xmm0
    mov rax, SYS_CLOSE
    syscall
    movsd xmm0, [c_1]
    call push_num
    pop rbx
    ret


; ---------------------------------------------------------------------
;  argc() -> число аргументов после имени скрипта
; ---------------------------------------------------------------------
b_argc:
    ARITY 0
    mov rax, [argc_v]
    sub rax, 2
    jns .ok
    xor eax, eax
.ok:
    cvtsi2sd xmm0, rax
    call push_num
    ret

; ---------------------------------------------------------------------
;  env("NAME") -> значение переменной окружения или ""
; ---------------------------------------------------------------------
b_env:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; str {len,bytes}
    mov r13, [r12]             ; name len
    mov r14, [envp_ptr]
    test r14, r14
    jz .empty
.search:
    mov rbx, [r14]
    test rbx, rbx
    jz .empty
    xor ecx, ecx
.cmp:
    cmp rcx, r13
    jge .after
    movzx eax, byte [rbx+rcx]
    cmp al, '='
    je .nomatch
    movzx edx, byte [r12+8+rcx]
    cmp al, dl
    jne .nomatch
    inc rcx
    jmp .cmp
.after:
    cmp byte [rbx+r13], '='
    jne .nomatch
    lea rdi, [rbx+r13+1]
    call strlen_c
    mov rsi, rax
    lea rdi, [rbx+r13+1]
    call str_new
    jmp .push
.nomatch:
    add r14, 8
    jmp .search
.empty:
    xor esi, esi
    lea rdi, [s_version]
    call str_new
    jmp .push
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin
.push:
    mov rdi, rax
    call push_str
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------
;  exit(n) -> завершение процесса
; ---------------------------------------------------------------------
b_exit:
    ARITY 1
    call pop_num
    cvttsd2si rdi, xmm0
    mov rax, SYS_EXIT
    syscall

; ---------------------------------------------------------------------
;  pow(a,b) = exp(b*log(a)); при a<=0 -> 0
; ---------------------------------------------------------------------
b_pow:
    ARITY 2
    call pop_num               ; b
    movsd xmm1, xmm0
    call pop_num               ; a
    xorpd xmm2, xmm2
    comisd xmm0, xmm2
    jbe .zero
    sub rsp, 16
    movsd [rsp], xmm0          ; a
    movsd [rsp+8], xmm1        ; b
    ; ln(a) через x87: fyl2x считает st1*log2(st0) и снимает st0.
    ; Важно: каждый вызов должен оставлять x87-стек пустым, иначе после
    ; 4 вызовов (8 регистров st0..st7) стек переполняется и pow -> 0.
    fldln2
    fld qword [rsp]            ; st0=a, st1=ln2
    fyl2x                      ; st0=ln(a)
    fld qword [rsp+8]          ; st0=b, st1=ln(a)
    fmulp st1, st0             ; st0=b*ln(a)
    fstp qword [rsp]           ; результат в память, стек x87 пуст
    movsd xmm0, [rsp]
    add rsp, 16
    call exp_d
    call push_num
    ret
.zero:
    xorpd xmm0, xmm0
    call push_num
    ret

; ---------------------------------------------------------------------
;  round(x) -> ближайшее целое
; ---------------------------------------------------------------------
b_round:
    ARITY 1
    call pop_num
    roundsd xmm0, xmm0, 0x00   ; nearest
    call push_num
    ret


; =====================================================================
;  arg(n) -> строка: n-й аргумент после имени скрипта
; =====================================================================
b_arg:
    ARITY 1
    push rbx
    push r12
    call pop_num
    cvttsd2si r12, xmm0
    add r12, 2
    cmp r12, [argc_v]
    jge .empty
    mov rbx, [argv0]
    mov rdi, [rbx+r12*8]
    call strlen_c
    mov rsi, rax
    mov rdi, [rbx+r12*8]
    call str_new
    jmp .push
.empty:
    lea rdi, [argv0]
    xor esi, esi
    call str_new
.push:
    mov rdi, rax
    call push_str
    pop r12
    pop rbx
    ret

; =====================================================================
;  UTF-8 helper'ы. Строка — {len:u64, bytes...}; индекс символа — кодовая
;  точка, а не байт. Непрерывные байты 10xxxxxx — продолжение символа.
; =====================================================================
; utf8_len(rdi=bytes, rsi=byte_len) -> rax = число кодовых точек
utf8_len:
    xor eax, eax
    xor ecx, ecx
.loop:
    cmp rcx, rsi
    jge .done
    movzx edx, byte [rdi+rcx]
    and edx, 0xC0
    cmp edx, 0x80
    je .next
    inc rax
.next:
    inc rcx
    jmp .loop
.done:
    ret

; utf8_char_off(rdi=bytes, rsi=byte_len, rdx=char_index) -> rax=byte offset
; Если индекс за концом строки — возвращает byte_len.
utf8_char_off:
    xor eax, eax               ; байтовый offset
    xor ecx, ecx               ; пройдено символов
.loop:
    cmp rcx, rdx
    jge .done
    cmp rax, rsi
    jge .done
.skip:
    inc rax
    cmp rax, rsi
    jge .skipped
    movzx r8d, byte [rdi+rax]
    and r8d, 0xC0
    cmp r8d, 0x80
    je .skip
.skipped:
    inc rcx
    jmp .loop
.done:
    ret

; utf8_decode(rdi=ptr на начало символа) -> rax = кодовая точка
utf8_decode:
    movzx eax, byte [rdi]
    cmp al, 0x80
    jb .done
    mov ecx, eax
    and ecx, 0xE0
    cmp ecx, 0xC0
    je .two
    mov ecx, eax
    and ecx, 0xF0
    cmp ecx, 0xE0
    je .three
    mov ecx, eax
    and ecx, 0xF8
    cmp ecx, 0xF0
    je .four
    movzx eax, byte [rdi]      ; невалидный лид — как байт
    ret
.two:
    and eax, 0x1F
    shl eax, 6
    movzx ecx, byte [rdi+1]
    and ecx, 0x3F
    or eax, ecx
    ret
.three:
    and eax, 0x0F
    shl eax, 12
    movzx ecx, byte [rdi+1]
    and ecx, 0x3F
    shl ecx, 6
    or eax, ecx
    movzx ecx, byte [rdi+2]
    and ecx, 0x3F
    or eax, ecx
    ret
.four:
    and eax, 0x07
    shl eax, 18
    movzx ecx, byte [rdi+1]
    and ecx, 0x3F
    shl ecx, 12
    or eax, ecx
    movzx ecx, byte [rdi+2]
    and ecx, 0x3F
    shl ecx, 6
    or eax, ecx
    movzx ecx, byte [rdi+3]
    and ecx, 0x3F
    or eax, ecx
.done:
    ret

; =====================================================================
;  slen(s) -> длина в кодовых точках UTF-8
; =====================================================================
b_slen:
    ARITY 1
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    lea rdi, [rdx+8]
    mov rsi, [rdx]
    call utf8_len
    cvtsi2sd xmm0, rax
    call push_num
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  schr(s, i) -> кодовая точка символа i (0 вне диапазона)
; =====================================================================
b_schr:
    ARITY 2
    push rbx
    push r12
    call pop_num
    cvttsd2si rbx, xmm0
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    xor eax, eax
    test rbx, rbx
    js .push
    lea rdi, [r12+8]
    mov rsi, [r12]
    call utf8_len
    cmp rbx, rax
    jge .zero
    lea rdi, [r12+8]
    mov rsi, [r12]
    mov rdx, rbx
    call utf8_char_off
    lea rdi, [r12+rax+8]
    call utf8_decode
    jmp .push
.zero:
    xor eax, eax
.push:
    cvtsi2sd xmm0, rax
    call push_num
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  blen(s) / bchr(s,i) — низкоуровневый доступ к байтам UTF-8
; =====================================================================
b_blen:
    ARITY 1
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov rax, [rdx]
    cvtsi2sd xmm0, rax
    call push_num
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

b_bchr:
    ARITY 2
    push rbx
    call pop_num
    cvttsd2si rbx, xmm0
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    xor eax, eax
    test rbx, rbx
    js .push
    cmp rbx, [rdx]
    jge .push
    movzx eax, byte [rdx+rbx+8]
.push:
    cvtsi2sd xmm0, rax
    call push_num
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  Строковые операции: strcat, substr, strfind, strcmp, streq
; =====================================================================
b_strcat:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r13, rdx               ; b
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; a
    mov r14, [r12]
    add r14, [r13]
    cmp r14, STRARENA*2
    ja .toolong
    lea rdi, [nazbuf]
    mov rsi, r12
    add rsi, 8
    mov rcx, [r12]
    rep movsb
    mov rsi, r13
    add rsi, 8
    mov rcx, [r13]
    rep movsb
    lea rdi, [nazbuf]
    mov rsi, r14
    call str_new
    mov rdi, rax
    call push_str
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.toolong:
    mov rdi, e_strfull
    mov rsi, e_strfull_len
    call die_lin
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

b_substr:
    ARITY 3
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_num
    cvttsd2si r14, xmm0        ; len (символы)
    call pop_num
    cvttsd2si r13, xmm0        ; start (символы)
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    lea rdi, [r12+8]
    mov rsi, [r12]
    call utf8_len
    mov r15, rax               ; всего символов
    test r13, r13
    jns .startok
    xor r13d, r13d
.startok:
    cmp r13, r15
    jle .startclamp
    mov r13, r15
.startclamp:
    test r14, r14
    jns .lenok
    xor r14d, r14d
.lenok:
    mov rax, r15
    sub rax, r13
    cmp r14, rax
    jle .lenclamp
    mov r14, rax
.lenclamp:
    ; начало в байтах
    lea rdi, [r12+8]
    mov rsi, [r12]
    mov rdx, r13
    call utf8_char_off
    mov rbx, rax
    ; конец в байтах: start + len символов
    mov rdx, r13
    add rdx, r14
    lea rdi, [r12+8]
    mov rsi, [r12]
    call utf8_char_off
    sub rax, rbx
    mov r14, rax               ; длина в байтах
    lea rsi, [r12+rbx+8]
    lea rdi, [nazbuf]
    mov rcx, r14
    rep movsb
    lea rdi, [nazbuf]
    mov rsi, r14
    call str_new
    mov rdi, rax
    call push_str
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

b_strfind:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r13, rdx               ; needle
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; hay
    mov r14, [r12]             ; hlen
    mov r15, [r13]             ; nlen
    test r15, r15
    jz .zero
    mov rax, r14
    sub rax, r15
    js .none
    mov rbx, rax               ; последний возможный старт
    xor r10d, r10d             ; i
.outer:
    cmp r10, rbx
    jg .none
    xor r11d, r11d
.inner:
    cmp r11, r15
    jge .found
    movzx eax, byte [r12+r10+8]
    movzx ecx, byte [r13+r11+8]
    cmp eax, ecx
    jne .next
    inc r10
    inc r11
    jmp .inner
.next:
    sub r10, r11
    inc r10
    jmp .outer
.found:
    sub r10, r11
    mov r9, r10                ; найденный байтовый offset
    xor r8d, r8d               ; индекс символа
    xor ecx, ecx
.count:
    cmp rcx, r9
    jge .countdone
    movzx eax, byte [r12+rcx+8]
    and eax, 0xC0
    cmp eax, 0x80
    je .countnext
    inc r8
.countnext:
    inc rcx
    jmp .count
.countdone:
    mov rax, r8
    jmp .push
.zero:
    xor eax, eax
    jmp .push
.none:
    mov rax, -1
.push:
    cvtsi2sd xmm0, rax
    call push_num
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

b_strcmp:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r13, rdx               ; b
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; a
    mov r14, [r12]
    cmp r14, [r13]
    jle .minok
    mov r14, [r13]
.minok:
    xor ebx, ebx
.loop:
    cmp rbx, r14
    jge .prefix
    movzx eax, byte [r12+rbx+8]
    movzx ecx, byte [r13+rbx+8]
    cmp eax, ecx
    jb .less
    ja .greater
    inc rbx
    jmp .loop
.prefix:
    mov rax, [r12]
    cmp rax, [r13]
    jl .less
    jg .greater
    xor eax, eax
    jmp .push
.less:
    mov rax, -1
    jmp .push
.greater:
    mov eax, 1
.push:
    cvtsi2sd xmm0, rax
    call push_num
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

b_streq:
    ARITY 2
    call b_strcmp
    call pop_num
    xorpd xmm1, xmm1
    ucomisd xmm0, xmm1
    sete al
    movzx eax, al
    cvtsi2sd xmm0, rax
    call push_num
    ret


; =====================================================================
;  grad(fname, x) / gradm(fname, m) — численная производная
;  fname — имя пользовательской функции от одного аргумента.
; =====================================================================
b_grad:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_num
    movq r12, xmm0             ; x
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    lea rdi, [rdx+8]
    mov rsi, [rdx]
    call func_find
    cmp rax, -1
    je .nofunc
    mov rbx, rax
    call chk_arity1
    movq xmm1, r12
    addsd xmm1, [c_1e5]
    movapd xmm0, xmm1
    call push_num
    mov rdi, rbx
    mov esi, 1
    call call_user
    call pop_num
    movq r14, xmm0             ; y+
    movq xmm1, r12
    subsd xmm1, [c_1e5]
    movapd xmm0, xmm1
    call push_num
    mov rdi, rbx
    mov esi, 1
    call call_user
    call pop_num
    movq xmm1, r14
    subsd xmm1, xmm0
    divsd xmm1, [c_2e5]
    movapd xmm0, xmm1
    call push_num
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin
.nofunc:
    mov rdi, e_badfn
    mov rsi, e_badfn_len
    call die_lin

b_gradm:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_mat
    mov r12, rdi               ; m
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    lea rdi, [rdx+8]
    mov rsi, [rdx]
    call func_find
    cmp rax, -1
    je .nofunc
    mov rbx, rax
    call chk_arity1
    mov rdi, [r12]
    mov rsi, [r12+8]
    call mkmatrix
    mov r13, rax               ; результат
    mov r15, [r12]
    imul r15, [r12+8]          ; всего элементов
    xor r14d, r14d             ; индекс
.loop:
    cmp r14, r15
    jge .done
    mov rax, [r12+r14*8+16]    ; исходное (биты)
    push rax
    movq xmm0, rax
    addsd xmm0, [c_1e5]
    movsd [r12+r14*8+16], xmm0
    mov rdi, r12
    call push_mat
    mov rdi, rbx
    mov esi, 1
    call call_user
    call pop_num
    movq rax, xmm0
    push rax                   ; y+  [rsp]=y+, [rsp+8]=orig
    mov rax, [rsp+8]
    movq xmm1, rax
    subsd xmm1, [c_1e5]
    movsd [r12+r14*8+16], xmm1
    mov rdi, r12
    call push_mat
    mov rdi, rbx
    mov esi, 1
    call call_user
    call pop_num
    movq rcx, xmm0             ; y-
    mov rax, [rsp+8]           ; исходное
    mov [r12+r14*8+16], rax
    mov rax, [rsp]             ; y+
    add rsp, 16
    movq xmm1, rax
    movq xmm0, rcx
    subsd xmm1, xmm0
    divsd xmm1, [c_2e5]
    movsd [r13+r14*8+16], xmm1
    inc r14
    jmp .loop
.done:
    mov rdi, r13
    call push_mat
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin
.nofunc:
    mov rdi, e_badfn
    mov rsi, e_badfn_len
    call die_lin

; chk_arity1(rbx = индекс функции)
chk_arity1:
    mov rcx, rbx
    imul rcx, 40
    lea r10, [fns]
    cmp qword [r10+rcx+32], 1
    jne .bad
    ret
.bad:
    mov rdi, e_args
    mov rsi, e_args_len
    call die_lin


; =====================================================================
;  v0.4 G2: reverse-mode autograd
;  tape_record(op, in1, in2, out, aux) — запись узла, если лента включена
;  op: 1 matmul, 2 addm, 3 subm, 4 mulm, 5 scalem,
;      6 tanhm, 7 transpose, 8 colsum, 9 rowsum, 10 softmax,
;      11 crossentropy, 12 relu, 13 sigmoid, 14 masked_crossentropy
; =====================================================================
tape_record:
    cmp qword [tape_on], 0
    je .ret
    mov rax, [tape_n]
    cmp rax, TAPE_MAX
    jge .full
    mov r9, rax
    imul r9, TAPE_NODE
    lea r10, [tape_nodes]
    add r10, r9
    mov [r10], rdi
    mov [r10+8], rsi
    mov [r10+16], rdx
    mov [r10+24], rcx
    mov [r10+32], r8
    inc qword [tape_n]
.ret:
    ret
.full:
    mov rdi, e_tapefull
    mov rsi, e_tapefull_len
    call die_lin

; --- ag_bin(rdi = обработчик, rsi = A, rdx = B) -> rax = C ---
ag_bin:
    push rbx
    push r12
    push r13
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov qword [cb_argc], 2
    mov rdi, r12
    call push_mat
    mov rdi, r13
    call push_mat
    call rbx
    call pop_val
    mov rax, rdx
    pop r13
    pop r12
    pop rbx
    ret

; --- ag_un(rdi = обработчик, rsi = A) -> rax = C ---
ag_un:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov qword [cb_argc], 1
    mov rdi, r12
    call push_mat
    call rbx
    call pop_val
    mov rax, rdx
    pop r12
    pop rbx
    ret

; --- ag_mm(rdi = A, rsi = B) -> rax = A*B ---
ag_mm:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov qword [cb_argc], 2
    mov rdi, rbx
    call push_mat
    mov rdi, r12
    call push_mat
    call b_matmul
    call pop_val
    mov rax, rdx
    pop r12
    pop rbx
    ret

; --- ag_ones(rdi = rows, rsi = cols) -> rax = ones ---
ag_ones:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov qword [cb_argc], 2
    cvtsi2sd xmm0, rbx
    call push_num
    cvtsi2sd xmm0, r12
    call push_num
    call b_ones
    call pop_val
    mov rax, rdx
    pop r12
    pop rbx
    ret

; --- ag_scalem(rdi = A, rsi = биты k) -> rax = A*k ---
ag_scalem:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov qword [cb_argc], 2
    mov rdi, rbx
    call push_mat
    movq xmm0, r12
    call push_num
    call b_scalem
    call pop_val
    mov rax, rdx
    pop r12
    pop rbx
    ret

; --- ag_reduce(rdi = G, rsi = target) -> градиент формы target ---
; G имеет форму выхода broadcast; если target — 1×c / r×1 / 1×1,
; градиент сворачивается по строкам/столбцам.
ag_reduce:
    push rbx
    push r12
    mov rbx, rdi
    mov r12, rsi
    mov rax, [r12]
    cmp rax, [rbx]
    jne .notsame
    mov rax, [r12+8]
    cmp rax, [rbx+8]
    jne .notsame
    mov rax, rbx
    jmp .done
.notsame:
    cmp qword [r12], 1
    jne .rows1
    cmp qword [r12+8], 1
    jne .rows1
    lea rdi, [b_colsum]
    mov rsi, rbx
    call ag_un
    lea rdi, [b_rowsum]
    mov rsi, rax
    call ag_un
    jmp .done
.rows1:
    cmp qword [r12], 1
    jne .cols1
    lea rdi, [b_colsum]
    mov rsi, rbx
    call ag_un
    jmp .done
.cols1:
    cmp qword [r12+8], 1
    jne .bad
    lea rdi, [b_rowsum]
    mov rsi, rbx
    call ag_un
    jmp .done
.bad:
    mov rdi, e_dimew
    mov rsi, e_dimew_len
    call die_lin
.done:
    pop r12
    pop rbx
    ret

; --- ag_ce_dp(rdi = p, rsi = y) -> rax = scalar * y / p ---
ag_ce_dp:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov r12, rsi
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call mkmatrix
    mov r13, rax
    mov rcx, [rbx]
    imul rcx, [rbx+8]
    lea r14, [rbx+16]
    lea rdx, [r12+16]
    lea r8, [r13+16]
    movsd xmm5, [ag_scalar]
.l:
    test rcx, rcx
    jz .done
    movsd xmm0, [rdx]
    mulsd xmm0, xmm5
    divsd xmm0, [r14]
    movsd [r8], xmm0
    add r14, 8
    add rdx, 8
    add r8, 8
    dec rcx
    jmp .l
.done:
    mov rax, r13
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; --- ag_ce_dy(rdi = p) -> rax = scalar * ln(p) ---
ag_ce_dy:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call mkmatrix
    mov r12, rax
    mov r13, [rbx]
    imul r13, [rbx+8]
    lea r14, [rbx+16]
    lea rbx, [r12+16]
    movsd xmm5, [ag_scalar]
.l:
    test r13, r13
    jz .done
    movsd xmm0, [r14]
    call ln_d
    mulsd xmm0, xmm5
    movsd [rbx], xmm0
    add r14, 8
    add rbx, 8
    dec r13
    jmp .l
.done:
    mov rax, r12
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; --- ag_mce_dp(rdi=p, rsi=y, rdx=mask) -> rax = ag_scalar * mask*y/p ---
ag_mce_dp:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    mov r12, rsi
    mov r13, rdx
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call mkmatrix
    mov r14, rax
    mov r15, [rbx]
    xor rcx, rcx
    movsd xmm5, [ag_scalar]
.dp_row:
    cmp rcx, r15
    jge .dp_done
    movsd xmm6, [r13+16+rcx*8]
    ucomisd xmm6, [c_0]
    jbe .dp_nextrow
    mov rax, rcx
    imul rax, [rbx+8]
    lea r10, [rbx+16+rax*8]
    lea r11, [r12+16+rax*8]
    lea r8, [r14+16+rax*8]
    mov r9, [rbx+8]
.dp_col:
    test r9, r9
    jz .dp_nextrow
    movsd xmm0, [r11]
    mulsd xmm0, xmm6
    mulsd xmm0, xmm5
    ; p может подтечь до нуля: 1/0 даёт Inf, дальше весы становятся NaN
    ; и loss навсегда залипает на 1e9 (ln(0)). Ограничиваем знаменатель.
    movsd xmm1, [r10]
    ucomisd xmm1, [c_epsmce]
    jae .dp_div
    movsd xmm1, [c_epsmce]
.dp_div:
    divsd xmm0, xmm1
    movsd [r8], xmm0
    add r10, 8
    add r11, 8
    add r8, 8
    dec r9
    jnz .dp_col
.dp_nextrow:
    inc rcx
    jmp .dp_row
.dp_done:
    mov rax, r14
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; --- ag_mce_dy(rdi=p, rsi=mask) -> rax = ag_scalar * mask*ln(p) ---
ag_mce_dy:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov r12, rsi
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call mkmatrix
    mov r13, rax
    mov r14, [rbx]
    xor rcx, rcx
    movsd xmm5, [ag_scalar]
.dy_row:
    cmp rcx, r14
    jge .dy_done
    movsd xmm6, [r12+16+rcx*8]
    ucomisd xmm6, [c_0]
    jbe .dy_nextrow
    mov rax, rcx
    imul rax, [rbx+8]
    lea r10, [rbx+16+rax*8]
    lea r8, [r13+16+rax*8]
    mov r9, [rbx+8]
.dy_col:
    test r9, r9
    jz .dy_nextrow
    movsd xmm0, [r10]
    call ln_d
    mulsd xmm0, xmm6
    mulsd xmm0, xmm5
    movsd [r8], xmm0
    add r10, 8
    add r8, 8
    dec r9
    jnz .dy_col
.dy_nextrow:
    inc rcx
    jmp .dy_row
.dy_done:
    mov rax, r13
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; --- grad_get(rdi = ptr) -> rax = градиент или 0 ---
grad_get:
    push rbx
    push r12
    mov r12, rdi
    xor ebx, ebx
.l:
    cmp rbx, [gtab_n]
    jge .none
    mov rax, rbx
    shl rax, 4
    lea r10, [gtab]
    cmp [r10+rax], r12
    je .found
    inc rbx
    jmp .l
.found:
    mov rax, rbx
    shl rax, 4
    lea r10, [gtab]
    mov rax, [r10+rax+8]
    jmp .done
.none:
    xor eax, eax
.done:
    pop r12
    pop rbx
    ret

; --- grad_add(rdi = ptr, rsi = mat): накопить градиент ---
grad_add:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    xor ebx, ebx
    mov r14, [gtab_n]
.l:
    cmp rbx, r14
    jge .insert
    mov rax, rbx
    shl rax, 4
    lea r10, [gtab]
    cmp [r10+rax], r12
    je .found
    inc rbx
    jmp .l
.insert:
    cmp r14, GTAB_MAX
    jge .full
    mov rax, r14
    shl rax, 4
    lea r10, [gtab]
    mov [r10+rax], r12
    mov [r10+rax+8], r13
    inc qword [gtab_n]
    jmp .done
.found:
    mov rax, rbx
    shl rax, 4
    lea r10, [gtab]
    mov r15, [r10+rax+8]
    lea rdi, [b_addm]
    mov rsi, r15
    mov rdx, r13
    call ag_bin
    mov rcx, rbx
    shl rcx, 4
    lea r10, [gtab]
    mov [r10+rcx+8], rax
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.full:
    mov rdi, e_tapefull
    mov rsi, e_tapefull_len
    call die_lin

; =====================================================================
;  tape_start() / tape_stop() — управление лентой
; =====================================================================
b_tape_start:
    ARITY 0
    mov qword [tape_n], 0
    mov qword [gtab_n], 0
    mov qword [tape_on], 1
    movsd xmm0, [c_1]
    call push_num
    ret

b_tape_stop:
    ARITY 0
    mov qword [tape_on], 0
    movsd xmm0, [c_1]
    call push_num
    ret

; tape_len() — число узлов текущей ленты (R3.2: проверка реентерабельности)
b_tape_len:
    ARITY 0
    mov rax, [tape_n]
    cvtsi2sd xmm0, rax
    call push_num
    ret

; =====================================================================
;  grad_of(m) — накопленный градиент (или нули)
; =====================================================================
b_grad_of:
    ARITY 1
    push rbx
    call pop_mat
    mov rbx, rdi
    call grad_get
    test rax, rax
    jnz .push
    mov rdi, [rbx]
    mov rsi, [rbx+8]
    call mkmatrix
.push:
    mov rdi, rax
    call push_mat
    pop rbx
    ret

; =====================================================================
;  backward(out, dout) — обратный проход по ленте
; =====================================================================
b_backward:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_mat               ; dout
    mov r13, rdi
    call pop_mat               ; out
    mov r12, rdi
    mov rax, [r12]
    cmp rax, [r13]
    jne .dim
    mov rax, [r12+8]
    cmp rax, [r13+8]
    jne .dim
    mov rax, [tape_on]
    push rax
    mov qword [tape_on], 0
    mov qword [gtab_n], 0
    mov rdi, r12
    mov rsi, r13
    call grad_add
    mov r14, [tape_n]
    test r14, r14
    jz .fin
    dec r14
.loop:
    mov rax, r14
    imul rax, TAPE_NODE
    lea rbx, [tape_nodes]
    add rbx, rax
    mov rdi, [rbx+24]
    call grad_get
    test rax, rax
    jz .next
    mov r15, rax
    mov rax, [rbx]
    cmp rax, 1
    je .op_mm
    cmp rax, 2
    je .op_add
    cmp rax, 3
    je .op_sub
    cmp rax, 4
    je .op_mul
    cmp rax, 5
    je .op_scale
    cmp rax, 6
    je .op_tanh
    cmp rax, 7
    je .op_trans
    cmp rax, 8
    je .op_colsum
    cmp rax, 9
    je .op_rowsum
    cmp rax, 10
    je .op_softmax
    cmp rax, 11
    je .op_ce
    cmp rax, 12
    je .op_relu
    cmp rax, 13
    je .op_sigmoid
    cmp rax, 14
    je .op_mce
    cmp rax, 15
    je .op_rowslice
    cmp rax, 16
    je .op_attn
    cmp rax, 17
    je .op_attn_causal
    jmp .next
.op_mm:
    ; dA = dOut * B^T
    lea rdi, [b_transpose]
    mov rsi, [rbx+16]
    call ag_un
    mov rdi, r15
    mov rsi, rax
    call ag_mm
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    ; dB = A^T * dOut
    lea rdi, [b_transpose]
    mov rsi, [rbx+8]
    call ag_un
    mov rdi, rax
    mov rsi, r15
    call ag_mm
    mov rdi, [rbx+16]
    mov rsi, rax
    call grad_add
    jmp .next
.op_add:
    mov rdi, r15
    mov rsi, [rbx+8]
    call ag_reduce
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    mov rdi, r15
    mov rsi, [rbx+16]
    call ag_reduce
    mov rdi, [rbx+16]
    mov rsi, rax
    call grad_add
    jmp .next
.op_sub:
    mov rdi, r15
    mov rsi, [rbx+8]
    call ag_reduce
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    mov rdi, r15
    mov rsi, [c_m1]
    call ag_scalem
    mov rdi, rax
    mov rsi, [rbx+16]
    call ag_reduce
    mov rdi, [rbx+16]
    mov rsi, rax
    call grad_add
    jmp .next
.op_mul:
    lea rdi, [b_mulm]
    mov rsi, r15
    mov rdx, [rbx+16]
    call ag_bin
    mov rdi, rax
    mov rsi, [rbx+8]
    call ag_reduce
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    lea rdi, [b_mulm]
    mov rsi, r15
    mov rdx, [rbx+8]
    call ag_bin
    mov rdi, rax
    mov rsi, [rbx+16]
    call ag_reduce
    mov rdi, [rbx+16]
    mov rsi, rax
    call grad_add
    jmp .next
.op_scale:
    mov rdi, r15
    mov rsi, [rbx+32]
    call ag_scalem
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    jmp .next
.op_tanh:
    lea rdi, [b_dtanhm]
    mov rsi, [rbx+8]
    call ag_un
    jmp .act_mul
.op_relu:
    lea rdi, [map_drelu]
    mov rsi, [rbx+8]
    call ag_un
    jmp .act_mul
.op_sigmoid:
    lea rdi, [map_dsig]
    mov rsi, [rbx+8]
    call ag_un
.act_mul:
    mov rdx, rax
    lea rdi, [b_mulm]
    mov rsi, r15
    call ag_bin
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    jmp .next
.op_trans:
    lea rdi, [b_transpose]
    mov rsi, r15
    call ag_un
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    jmp .next
.op_colsum:
    mov rax, [rbx+8]
    mov rdi, [rax]
    mov esi, 1
    call ag_ones
    mov rdi, rax
    mov rsi, r15
    call ag_mm
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    jmp .next
.op_rowsum:
    mov rax, [rbx+8]
    mov rsi, [rax+8]
    mov edi, 1
    call ag_ones
    mov rdi, r15
    mov rsi, rax
    call ag_mm
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    jmp .next
.op_softmax:
    ; dIn = Y .* (dOut - rowsum(dOut .* Y)), Y = softmax(A)
    lea rdi, [b_mulm]
    mov rsi, r15
    mov rdx, [rbx+24]
    call ag_bin
    lea rdi, [b_rowsum]
    mov rsi, rax
    call ag_un
    mov rdx, rax
    lea rdi, [b_subm]
    mov rsi, r15
    call ag_bin
    mov rdx, rax
    lea rdi, [b_mulm]
    mov rsi, [rbx+24]
    call ag_bin
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    jmp .next
.op_ce:
    ; L = -(1/r)*sum(y*ln(p)); dP = scalar*y/p, dY = scalar*ln(p)
    mov rax, [rbx+8]
    mov rcx, [rax]
    test rcx, rcx
    jz .next
    movsd xmm0, [r15+16]
    mulsd xmm0, [c_m1]
    cvtsi2sd xmm1, rcx
    divsd xmm0, xmm1
    movsd [ag_scalar], xmm0
    mov rdi, [rbx+8]
    mov rsi, [rbx+16]
    call ag_ce_dp
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    mov rdi, [rbx+8]
    call ag_ce_dy
    mov rdi, [rbx+16]
    mov rsi, rax
    call grad_add
    jmp .next
.op_mce:
    ; L = -(1/n)*sum(mask*y*ln(p)); dP = -(dOut/n)*mask*y/p
    ; n пересчитывается из маски узла: глобальный счётчик мог быть
    ; перезаписан последующим forward (например, val-loss).
    movsd xmm1, [c_0]
    mov rax, [rbx+32]
    mov rcx, [rax]
    lea rdx, [rax+16]
.mce_cnt:
    test rcx, rcx
    jz .mce_cnt_done
    addsd xmm1, [rdx]
    add rdx, 8
    dec rcx
    jnz .mce_cnt
.mce_cnt_done:
    movsd xmm0, [r15+16]
    mulsd xmm0, [c_m1]
    ucomisd xmm1, [c_0]
    jbe .next
    divsd xmm0, xmm1
    movsd [ag_scalar], xmm0
    mov rdi, [rbx+8]
    mov rsi, [rbx+16]
    mov rdx, [rbx+32]
    call ag_mce_dp
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    mov rdi, [rbx+8]
    mov rsi, [rbx+32]
    call ag_mce_dy
    mov rdi, [rbx+16]
    mov rsi, rax
    call grad_add
    jmp .next
.op_rowslice:
    ; r15 = G(out) формы n×cols; узел: [rbx+8]=m, [rbx+16]=r0(int64), [rbx+32]=n(int64)
    ; GM = нули формы m; строки r0..r0+n-1 получают G(out)
    mov rdi, r15
    mov rsi, [rbx+8]
    mov rdx, [rbx+16]
    mov rcx, [rbx+32]
    call rs_adjoint
    mov rdi, [rbx+8]
    mov rsi, rax
    call grad_add
    jmp .next
.op_attn:
    ; op=16 backward: плотный пересчёт из входов узла (atn_*[pos]).
    ; S = sc·q·kᵀ; Sm = S+mask; A = softmax(Sm); dA = dout·vᵀ;
    ; dS = sc·A⊙(dA − rowsum(dA⊙A)); dQ = dS·k; dK = dSᵀ·q; dV = Aᵀ·dout.
    ; Память: плотные T×B — v1 (корректность прежде всего); тайловый
    ; backward — оптимизация v2 при необходимости.
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov [od_pos], r14          ; позиция ленты = индекс atn_*
    mov r12, [rbx+8]           ; q
    mov r13, [rbx+16]          ; k
    mov [od_q], r12
    mov [od_k], r13
    lea rax, [atn_v]
    mov rcx, [od_pos]
    mov rdx, [rax + rcx*8]
    mov [od_v], rdx
    lea rax, [atn_mask]
    mov rdx, [rax + rcx*8]
    mov [od_mask], rdx
    lea rax, [atn_sc]
    mov rcx, [od_pos]
    movsd xmm0, [rax + rcx*8]
    movsd [od_sc], xmm0
    mov rax, [r12]
    mov [od_T], rax            ; T
    mov rax, [r13]
    mov [od_B], rax            ; B
    ; S = q·kᵀ
    lea rdi, [b_transpose]
    mov rsi, r13
    call ag_un
    mov rdi, r12
    mov rsi, rax
    call ag_mm
    mov [od_S], rax
    ; S *= sc (poplementno)
    movsd xmm0, [od_sc]
    mov r12, [od_S]
    mov rax, [od_T]
    imul rax, [od_B]
    mov [od_n], rax
    xor ecx, ecx
.atw_scale_l:
    cmp rcx, [od_n]
    jge .atw_scale_done
    movsd xmm1, [r12 + rcx*8 + 16]
    mulsd xmm1, xmm0
    movsd [r12 + rcx*8 + 16], xmm1
    inc rcx
    jmp .atw_scale_l
.atw_scale_done:
    ; Sm = S + mask
    lea rdi, [b_addm]
    mov rsi, [od_S]
    mov rdx, [od_mask]
    call ag_bin
    mov [od_Sm], rax
    ; A = softmax(Sm)
    lea rdi, [b_softmax]
    mov rsi, rax
    call ag_un
    mov [od_A], rax
    ; dA = dout·vᵀ
    lea rdi, [b_transpose]
    mov rsi, [od_v]
    call ag_un
    mov rdi, r15               ; dout
    mov rsi, rax
    call ag_mm
    mov [od_dA], rax
    ; буфер dS T×B
    mov rdi, [od_T]
    mov rsi, [od_B]
    call mkmatrix
    mov [od_dS], rax
    ; построчно: rs = Σ_j dA·A; dS = sc·A·(dA−rs)
    xor r14d, r14d             ; i (r14 вытеснен — восстановится pop-ом)
.atw_rowl:
    cmp r14, [od_T]
    jge .atw_rowl_done
    xorps xmm0, xmm0
    movsd [od_rs], xmm0
    xor r9d, r9d
.atw_suml:
    cmp r9, [od_B]
    jge .atw_suml_done
    mov rax, r14
    imul rax, [od_B]
    add rax, r9
    mov rcx, [od_dA]
    movsd xmm1, [rcx + rax*8 + 16]
    mov rcx, [od_A]
    movsd xmm2, [rcx + rax*8 + 16]
    mulsd xmm1, xmm2
    movsd xmm3, [od_rs]
    addsd xmm3, xmm1
    movsd [od_rs], xmm3
    inc r9
    jmp .atw_suml
.atw_suml_done:
    movsd xmm0, [od_sc]
    xor r9d, r9d
.atw_writel:
    cmp r9, [od_B]
    jge .atw_writel_done
    mov rax, r14
    imul rax, [od_B]
    add rax, r9
    mov rcx, [od_dA]
    movsd xmm1, [rcx + rax*8 + 16]
    subsd xmm1, [od_rs]
    mov rcx, [od_A]
    movsd xmm2, [rcx + rax*8 + 16]
    mulsd xmm1, xmm2
    mulsd xmm1, xmm0
    mov rcx, [od_dS]
    movsd [rcx + rax*8 + 16], xmm1
    inc r9
    jmp .atw_writel
.atw_writel_done:
    inc r14
    jmp .atw_rowl
.atw_rowl_done:
    ; dQ = dS·k → grad_add(q)
    mov rdi, [od_dS]
    mov rsi, [od_k]
    call ag_mm
    mov rdi, [od_q]
    mov rsi, rax
    call grad_add
    ; dK = dSᵀ·q → grad_add(k)
    lea rdi, [b_transpose]
    mov rsi, [od_dS]
    call ag_un
    mov rdi, rax
    mov rsi, [od_q]
    call ag_mm
    mov rdi, [od_k]
    mov rsi, rax
    call grad_add
    ; dV = Aᵀ·dout → grad_add(v)
    lea rdi, [b_transpose]
    mov rsi, [od_A]
    call ag_un
    mov rdi, rax
    mov rsi, r15               ; dout
    call ag_mm
    mov rdi, [od_v]
    mov rsi, rax
    call grad_add
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    jmp .next
.op_attn_causal:
    ; op=17 backward: flash-стиль — тайловый пересчёт из входов узла
    ; (atn_*[pos]), плотных T×B НЕТ. St=sc·q·kᵀ, каузально j>i → -1e9;
    ; A=softmax(St); dA=dout·vᵀ; dSt=sc·A⊙(dA−rowsum(dA⊙A));
    ; dQ+=dSt·k; dK+=dStᵀ·q; dV+=Aᵀ·dout. Математика ≡ v1 (плотный
    ; op=16), порядок суммирования по тайлам → fp-дрейф ~1e-16.
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov [act_pos], r14         ; позиция ленты = индекс atn_*
    mov r12, [rbx+8]           ; q
    mov r13, [rbx+16]          ; k
    mov [act_q], r12
    mov [act_k], r13
    lea rax, [atn_v]
    mov rcx, [act_pos]
    mov rdx, [rax + rcx*8]
    mov [act_v], rdx
    mov rax, [r12]
    mov [act_T], rax           ; T
    mov rax, [r13]
    mov [act_B], rax           ; B
    mov rax, [r12+8]
    mov [act_D], rax           ; D
    mov rax, [rdx+8]
    mov [act_DV], rax          ; Dv
    lea rax, [atn_sc]
    mov rcx, [act_pos]
    movsd xmm0, [rax + rcx*8]
    movsd [od_sc], xmm0        ; биты sc
    ; KT = kᵀ [D×B], VT = vᵀ [Dv×B] — один раз
    lea rdi, [b_transpose]
    mov rsi, [act_k]
    call ag_un
    mov [act_KT], rax
    lea rdi, [b_transpose]
    mov rsi, [act_v]
    call ag_un
    mov [act_VT], rax
    ; dQ/dK/dV — плотные нулевые аккумуляторы
    mov rdi, [act_T]
    mov rsi, [act_D]
    call mkmatrix
    mov [act_dQ], rax
    mov rdi, [act_B]
    mov rsi, [act_D]
    call mkmatrix
    mov [act_dK], rax
    mov rdi, [act_B]
    mov rsi, [act_DV]
    call mkmatrix
    mov [act_dV], rax
    mov qword [act_i0], 0
.actb_tile:
    mov rax, [act_i0]
    cmp rax, [act_T]
    jge .actb_done
    mov rax, [act_T]
    sub rax, [act_i0]
    cmp rax, ATTN_TILE
    jle .actb_tr_ok
    mov rax, ATTN_TILE
.actb_tr_ok:
    mov [act_tr], rax
    ; Qt = q[i0..i0+tr)
    mov rdi, [act_tr]
    mov rsi, [act_D]
    call mkmatrix
    mov [act_Qt], rax
    xor r12d, r12d
.actb_qcp:
    cmp r12, [act_tr]
    jge .actb_qcp_done
    mov rax, [act_i0]
    add rax, r12
    imul rax, [act_D]
    shl rax, 3
    mov rsi, [act_q]
    add rsi, rax
    add rsi, 16
    mov rax, r12
    imul rax, [act_D]
    shl rax, 3
    mov rdi, [act_Qt]
    add rdi, rax
    add rdi, 16
    mov rcx, [act_D]
    rep movsq
    inc r12
    jmp .actb_qcp
.actb_qcp_done:
    ; Ot = dout[i0..i0+tr)
    mov rdi, [act_tr]
    mov rsi, [act_DV]
    call mkmatrix
    mov [act_Ot], rax
    xor r12d, r12d
.actb_ocp:
    cmp r12, [act_tr]
    jge .actb_ocp_done
    mov rax, [act_i0]
    add rax, r12
    imul rax, [act_DV]
    shl rax, 3
    mov rsi, r15               ; dout
    add rsi, rax
    add rsi, 16
    mov rax, r12
    imul rax, [act_DV]
    shl rax, 3
    mov rdi, [act_Ot]
    add rdi, rax
    add rdi, 16
    mov rcx, [act_DV]
    rep movsq
    inc r12
    jmp .actb_ocp
.actb_ocp_done:
    ; St = Qt·KT; ×sc; каузальная маска j>i → -1e9
    mov rdi, [act_Qt]
    mov rsi, [act_KT]
    call ag_mm
    mov [act_St], rax
    movsd xmm0, [od_sc]
    mov r12, [act_St]
    mov rax, [act_tr]
    imul rax, [act_B]
    shl rax, 3
    mov [act_n], rax
    xor r10d, r10d
.actb_scale:
    cmp r10, [act_n]
    jge .actb_scale_done
    movsd xmm1, [r12 + r10 + 16]
    mulsd xmm1, xmm0
    movsd [r12 + r10 + 16], xmm1
    add r10, 8
    jmp .actb_scale
.actb_scale_done:
    mov r10, [act_St]
    mov eax, -1000000000
    cvtsi2sd xmm7, eax
    xor r12d, r12d
.actb_mask_r:
    cmp r12, [act_tr]
    jge .actb_mask_done
    mov rax, [act_i0]
    add rax, r12
    lea rcx, [rax + 1]
.actb_mask_j:
    cmp rcx, [act_B]
    jge .actb_mask_r_done
    mov rdx, r12
    imul rdx, [act_B]
    add rdx, rcx
    shl rdx, 3
    movsd [r10 + rdx + 16], xmm7
    inc rcx
    jmp .actb_mask_j
.actb_mask_r_done:
    inc r12
    jmp .actb_mask_r
.actb_mask_done:
    ; At = softmax(St); St освобождаем
    lea rdi, [b_softmax]
    mov rsi, [act_St]
    call ag_un
    mov [act_At], rax
    mov rdi, [act_St]
    call attn_release
    ; dA = Ot·VT  [tr×B]
    mov rdi, [act_Ot]
    mov rsi, [act_VT]
    call ag_mm
    mov [act_dA], rax
    ; dSt = sc·A⊙(dA − rowsum(dA⊙A))  [tr×B]
    mov rdi, [act_tr]
    mov rsi, [act_B]
    call mkmatrix
    mov [act_dSt], rax
    xor r14d, r14d             ; r (r14 вытеснен — восстановится pop-ом)
.actb_row:
    cmp r14, [act_tr]
    jge .actb_row_done
    xorps xmm0, xmm0
    movsd [act_rs], xmm0
    xor r9d, r9d
.actb_rs:
    cmp r9, [act_B]
    jge .actb_rs_done
    mov rax, r14
    imul rax, [act_B]
    add rax, r9
    shl rax, 3
    mov rcx, [act_dA]
    movsd xmm1, [rcx + rax + 16]
    mov rcx, [act_At]
    movsd xmm2, [rcx + rax + 16]
    mulsd xmm1, xmm2
    movsd xmm3, [act_rs]
    addsd xmm3, xmm1
    movsd [act_rs], xmm3
    inc r9
    jmp .actb_rs
.actb_rs_done:
    movsd xmm0, [od_sc]
    xor r9d, r9d
.actb_wr:
    cmp r9, [act_B]
    jge .actb_wr_done
    mov rax, r14
    imul rax, [act_B]
    add rax, r9
    shl rax, 3
    mov rcx, [act_dA]
    movsd xmm1, [rcx + rax + 16]
    subsd xmm1, [act_rs]
    mov rcx, [act_At]
    movsd xmm2, [rcx + rax + 16]
    mulsd xmm1, xmm2
    mulsd xmm1, xmm0
    mov rcx, [act_dSt]
    movsd [rcx + rax + 16], xmm1
    inc r9
    jmp .actb_wr
.actb_wr_done:
    inc r14
    jmp .actb_row
.actb_row_done:
    ; dQt = dSt·k [tr×D] → копирование в dQ[i0..i0+tr) (строки не пересекаются)
    mov rdi, [act_dSt]
    mov rsi, [act_k]
    call ag_mm
    mov [act_dQt], rax
    xor r12d, r12d
.actb_dqcp:
    cmp r12, [act_tr]
    jge .actb_dqcp_done
    mov rax, [act_i0]
    add rax, r12
    imul rax, [act_D]
    shl rax, 3
    mov rdi, [act_dQ]
    add rdi, rax
    add rdi, 16
    mov rax, r12
    imul rax, [act_D]
    shl rax, 3
    mov rsi, [act_dQt]
    add rsi, rax
    add rsi, 16
    mov rcx, [act_D]
    rep movsq
    inc r12
    jmp .actb_dqcp
.actb_dqcp_done:
    mov rdi, [act_dQt]
    call attn_release
    ; dKt = dStᵀ·Qt [B×D]; dK += dKt
    lea rdi, [b_transpose]
    mov rsi, [act_dSt]
    call ag_un
    mov [act_T1], rax          ; dStᵀ [B×tr]
    mov rdi, rax
    mov rsi, [act_Qt]
    call ag_mm
    mov [act_dKt], rax
    mov r12, [act_dK]
    mov r13, [act_dKt]
    mov rax, [act_B]
    imul rax, [act_D]
    shl rax, 3
    mov [act_n], rax
    xor r10d, r10d
.actb_kadd:
    cmp r10, [act_n]
    jge .actb_kadd_done
    movsd xmm1, [r12 + r10 + 16]
    addsd xmm1, [r13 + r10 + 16]
    movsd [r12 + r10 + 16], xmm1
    add r10, 8
    jmp .actb_kadd
.actb_kadd_done:
    ; освободить dKt, dSt, dStᵀ, Qt, dA
    mov rdi, [act_dKt]
    call attn_release
    mov rdi, [act_dSt]
    call attn_release
    mov rdi, [act_T1]
    call attn_release
    mov rdi, [act_Qt]
    call attn_release
    mov rdi, [act_dA]
    call attn_release
    ; dVt = Atᵀ·Ot [B×Dv]; dV += dVt
    lea rdi, [b_transpose]
    mov rsi, [act_At]
    call ag_un
    mov [act_T1], rax          ; Atᵀ [B×tr]
    mov rdi, rax
    mov rsi, [act_Ot]
    call ag_mm
    mov [act_dVt], rax
    mov r12, [act_dV]
    mov r13, [act_dVt]
    mov rax, [act_B]
    imul rax, [act_DV]
    shl rax, 3
    mov [act_n], rax
    xor r10d, r10d
.actb_vadd:
    cmp r10, [act_n]
    jge .actb_vadd_done
    movsd xmm1, [r12 + r10 + 16]
    addsd xmm1, [r13 + r10 + 16]
    movsd [r12 + r10 + 16], xmm1
    add r10, 8
    jmp .actb_vadd
.actb_vadd_done:
    ; освободить dVt, Atᵀ, At, Ot
    mov rdi, [act_dVt]
    call attn_release
    mov rdi, [act_T1]
    call attn_release
    mov rdi, [act_At]
    call attn_release
    mov rdi, [act_Ot]
    call attn_release
    mov rdi, [act_i0]
    add rdi, [act_tr]
    mov [act_i0], rdi
    jmp .actb_tile
.actb_done:
    ; KT/VT больше не нужны
    mov rdi, [act_KT]
    call attn_release
    mov rdi, [act_VT]
    call attn_release
    ; градиенты в gtab
    mov rdi, [act_q]
    mov rsi, [act_dQ]
    call grad_add
    mov rdi, [act_k]
    mov rsi, [act_dK]
    call grad_add
    mov rdi, [act_v]
    mov rsi, [act_dV]
    call grad_add
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    jmp .next
.next:
    test r14, r14
    jz .fin
    dec r14
    jmp .loop
.fin:
    pop rax
    mov [tape_on], rax
    movsd xmm0, [c_1]
    call push_num
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.dim:
    mov rdi, e_dimew
    mov rsi, e_dimew_len
    call die_lin


; =====================================================================
;  Реестр живых матриц и консервативный сборщик мусора
; =====================================================================
mat_reg:                        ; rdi = блок; сохраняет rax/rbx/r12-r15
    push rcx
    push rdx
    push rsi
    push r10
    push r11
    xor ecx, ecx
    mov r10, [mlive_n]
.l:
    cmp rcx, r10
    jge .add
    lea r11, [mlive]
    cmp [r11+rcx*8], rdi
    je .done
    inc rcx
    jmp .l
.add:
    cmp r10, MLIVE_MAX
    jge .done
    lea r11, [mlive]
    mov [r11+r10*8], rdi
    inc r10
    mov [mlive_n], r10
.done:
    pop r11
    pop r10
    pop rsi
    pop rdx
    pop rcx
    ret

mat_unreg:                      ; rdi = блок
    lea r11, [mlive]
    xor ecx, ecx
    mov r10, [mlive_n]
.l:
    cmp rcx, r10
    jge .done
    cmp [r11+rcx*8], rdi
    jne .next
    mov qword [r11+rcx*8], 0
    jmp .done
.next:
    inc rcx
    jmp .l
.done:
    ret

; --- v0.7.0.1: хеш-таблица корней GC ---
; Раньше mark_root делал линейный поиск по mlive (до 8192 указателей) для
; каждого из ~133000 корней (vars + ostack + до 1 МБ стека). При обучении
; это десятки миллионов сравнений на каждый gc(). Теперь таблица mhash
; строится один раз за gc, а поиск стал O(1) с линейным probing.
hash_idx:                       ; rdi = указатель -> rax = слот в mhash
    mov rax, rdi
    shr rax, 12                 ; mmap-блоки выровнены на страницу
    imul rax, -1640531535      ; 0x9E3779B1 со знаком (без предупреждения nasm)
    and rax, MHASH_SIZE-1
    ret

mark_root:                      ; rdi = возможный указатель
    test rdi, rdi
    jz .done
    call hash_idx
    mov rdx, rax
.l:
    mov rcx, [mhash+rdx*8]
    test rcx, rcx
    jz .done                    ; пустой слот: такого блока в mlive нет
    lea rcx, [rcx-1]
    cmp [mlive+rcx*8], rdi
    je .found
    add rdx, 1
    and rdx, MHASH_SIZE-1
    jmp .l
.found:
    lea r10, [mmarks]
    mov byte [r10+rcx], 1
.done:
    ret

b_gc:
    ARITY 0
    push rbx
    push r12
    push r13
    push r14
    push r15
    ; сброс отметок
    lea rdi, [mmarks]
    xor eax, eax
    mov rcx, MLIVE_MAX
    rep stosb
    ; v0.7.0.1: один раз строим хеш живых матриц, чтобы mark_root был O(1)
    lea rdi, [mhash]
    xor eax, eax
    mov rcx, MHASH_SIZE
    rep stosq
    xor r14d, r14d
    mov r15, [mlive_n]
.hashfill:
    cmp r14, r15
    jge .rootstart
    mov rdi, [mlive+r14*8]
    test rdi, rdi
    jz .hashnext
    call hash_idx
    mov rdx, rax
.hashprobe:
    mov rcx, [mhash+rdx*8]
    test rcx, rcx
    jnz .hashcoll
    lea rcx, [r14+1]
    mov [mhash+rdx*8], rcx
    jmp .hashnext
.hashcoll:
    add rdx, 1
    and rdx, MHASH_SIZE-1
    jmp .hashprobe
.hashnext:
    inc r14
    jmp .hashfill
    ; корни: таблица переменных целиком (включая сохранённые фреймы)
.rootstart:
    lea r12, [vars]
    mov r13, MAXVAR*4
.rootv:
    mov rdi, [r12]
    call mark_root
    add r12, 8
    dec r13
    jnz .rootv
    ; корни: стек выражений целиком
    lea r12, [ostack]
    mov r13, MAXOSTK*2
.rooto:
    mov rdi, [r12]
    call mark_root
    add r12, 8
    dec r13
    jnz .rooto
    ; корни: возвращаемое значение и аргументы matmul
    mov rdi, [ret_val]
    call mark_root
    mov rdi, [ret_tag]
    call mark_root
    lea r12, [mat_args]
    mov r13, 256
.rootm:
    mov rdi, [r12]
    call mark_root
    add r12, 8
    dec r13
    jnz .rootm
    ; корни: узлы ленты {in1, in2, out} — in2/out важны для живого градиента
    lea r12, [tape_nodes]
    mov r13, [tape_n]
    test r13, r13
    jz .roottd
.roott:
    mov rdi, [r12+8]
    call mark_root
    mov rdi, [r12+16]
    call mark_root
    mov rdi, [r12+24]
    call mark_root
    add r12, TAPE_NODE
    dec r13
    jnz .roott
.roottd:
    ; корни: gtab {ptr, grad}
    lea r12, [gtab]
    mov r13, [gtab_n]
    test r13, r13
    jz .rootgd
.rootg:
    mov rdi, [r12]
    call mark_root
    mov rdi, [r12+8]
    call mark_root
    add r12, 16
    dec r13
    jnz .rootg
.rootgd:
    ; корни: консервативно — стек процесса до stack_top (не более 1 МБ)
    mov r12, rsp
    mov r13, [stack_top]
    sub r13, r12
    test r13, r13
    js .sweep
    cmp r13, 1048576
    jbe .roots
    mov r13, 1048576
.roots:
    shr r13, 3
    jz .sweep
.rootst:
    mov rdi, [r12]
    call mark_root
    add r12, 8
    dec r13
    jnz .rootst
.sweep:
    lea r12, [mlive]
    lea r13, [mmarks]
    xor r14d, r14d             ; индекс
    xor r15d, r15d             ; освобождено
.sweepl:
    cmp r14, [mlive_n]
    jge .sweepdone
    mov rbx, [r12+r14*8]
    test rbx, rbx
    jz .next
    cmp byte [r13+r14], 0
    jne .next
    ; освободить: в пул mfree, если есть место
    mov rax, [mfree_n]
    cmp rax, 4096
    jge .unmap
    lea r10, [mfree]
    mov [r10+rax*8], rbx
    inc rax
    mov [mfree_n], rax
    jmp .freed
.unmap:
    mov rax, [rbx]
    imul rax, [rbx+8]
    shl rax, 3
    add rax, 16
    mov rdi, rbx
    mov rsi, rax
    mov rax, SYS_MUNMAP
    syscall
.freed:
    mov qword [r12+r14*8], 0
    inc r15
.next:
    inc r14
    jmp .sweepl
.sweepdone:
    ; компактировать mlive: убрать нулевые записи, иначе mlive_n
    ; насыщается и новые матрицы перестают регистрироваться (утечка)
    xor ebx, ebx               ; write index
    xor ecx, ecx               ; read index
    mov rdx, [mlive_n]
.compact:
    cmp rcx, rdx
    jge .compactdone
    lea r10, [mlive]
    mov rax, [r10+rcx*8]
    test rax, rax
    jz .cnext
    mov [r10+rbx*8], rax
    inc rbx
.cnext:
    inc rcx
    jmp .compact
.compactdone:
    mov [mlive_n], rbx
    cvtsi2sd xmm0, r15
    call push_num
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  NEIRO-азбука (NAZ): кодирование и декодирование
; =====================================================================

; naz_put_code(rdi = буфер, esi = индекс) -> rax = буфер после кода
naz_put_code:
    mov byte [rdi], 'n'
    lea rax, [naz_alpha]
    movzx ecx, byte [rax+rsi]
    mov [rdi+1], cl
    lea rax, [rdi+2]
    ret

; naz_glyph_index(edi = символ) -> rax = индекс 0..62 | -1
naz_glyph_index:
    xor ecx, ecx
    lea r8, [naz_alpha]
.l:
    cmp rcx, naz_alpha_len
    jge .none
    cmp byte [r8+rcx], dil
    je .found
    inc rcx
    jmp .l
.found:
    mov rax, rcx
    ret
.none:
    mov rax, -1
    ret

; naz_lookup(rdi = 2 байта UTF-8) -> rax:
;   0..32 — русская строчная, 100..132 — русская заглавная, -1 — не русская
naz_lookup:
    lea r8, [ru_lo]
    xor ecx, ecx
.lo:
    cmp rcx, 33
    jge .up
    mov ax, [rdi]
    cmp ax, [r8+rcx*2]
    je .lofound
    inc rcx
    jmp .lo
.lofound:
    mov rax, rcx
    ret
.up:
    lea r8, [ru_up]
    xor ecx, ecx
.upl:
    cmp rcx, 33
    jge .none
    mov ax, [rdi]
    cmp ax, [r8+rcx*2]
    je .upfound
    inc rcx
    jmp .upl
.upfound:
    lea rax, [rcx+100]
    ret
.none:
    mov rax, -1
    ret

; =====================================================================
;  nazbuka() / азбука() -> строка внутреннего алфавита NAZ (63 символа)
; =====================================================================
b_nazbuka:
    ARITY 0
    lea rdi, [naz_alpha]
    mov esi, naz_alpha_len
    call str_new
    mov rdi, rax
    call push_str
    ret

; =====================================================================
;  alphabet_ru() / алфавит_рус() -> русский алфавит строкой
; =====================================================================
b_abc_ru:
    ARITY 0
    lea rdi, [abc_ru]
    mov esi, abc_ru_len
    call str_new
    mov rdi, rax
    call push_str
    ret

; =====================================================================
;  alphabet_en() / алфавит_англ() -> английский алфавит строкой
; =====================================================================
b_abc_en:
    ARITY 0
    lea rdi, [abc_en]
    mov esi, abc_en_len
    call str_new
    mov rdi, rax
    call push_str
    ret

; =====================================================================
;  neiro(s) / нейро(s) -> строка в NEIRO-азбуке
; =====================================================================
b_neiro:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    mov r13, [r12]
    lea r14, [r12+8]
    lea r15, [nazbuf]
    ; маркер формата "_NAZ1_" — берём из naz_marker, без магических констант
    lea rsi, [naz_marker]
    mov ecx, naz_marker_len
    mov rdi, r15
    rep movsb
    mov r15, rdi
    xor ebx, ebx
.loop:
    cmp rbx, r13
    jge .fin
    movzx eax, byte [r14+rbx]
    cmp al, 0x80
    jae .utf8
    ; --- ASCII ---
    cmp al, 'a'
    jb .not_lower
    cmp al, 'z'
    ja .not_lower
    sub eax, 'a'
    mov rdi, r15
    mov esi, eax
    call naz_put_code
    mov r15, rax
    inc rbx
    jmp .loop
.not_lower:
    cmp al, 'A'
    jb .not_upper
    cmp al, 'Z'
    ja .not_upper
    mov rdi, r15
    mov esi, 59
    call naz_put_code
    mov r15, rax
    movzx eax, byte [r14+rbx]
    sub eax, 'A'
    mov rdi, r15
    mov esi, eax
    call naz_put_code
    mov r15, rax
    inc rbx
    jmp .loop
.not_upper:
    cmp al, ' '
    je .space
    cmp al, '.'
    je .dot
    cmp al, ','
    je .comma
    mov [r15], al
    inc r15
    inc rbx
    jmp .loop
.space:
    mov esi, 60
    jmp .punct
.dot:
    mov esi, 61
    jmp .punct
.comma:
    mov esi, 62
.punct:
    mov rdi, r15
    call naz_put_code
    mov r15, rax
    inc rbx
    jmp .loop
.utf8:
    ; русская буква? (все буквы — 2 байта UTF-8)
    lea rax, [rbx+1]
    cmp rax, r13
    jge .pass_utf8
    lea rdi, [r14+rbx]
    call naz_lookup
    cmp rax, -1
    je .pass_utf8
    mov r10, rax
    cmp r10, 100
    jb .ru_lower
    sub r10, 100
    mov rdi, r15
    mov esi, 59
    call naz_put_code
    mov r15, rax
.ru_lower:
    lea esi, [r10+26]
    mov rdi, r15
    call naz_put_code
    mov r15, rax
    add rbx, 2
    jmp .loop
.pass_utf8:
    ; скопировать UTF-8 последовательность как есть
    movzx eax, byte [r14+rbx]
    mov ecx, 1
    cmp al, 0xC0
    jb .pcopy
    mov ecx, 2
    cmp al, 0xE0
    jb .pcopy
    mov ecx, 3
    cmp al, 0xF0
    jb .pcopy
    mov ecx, 4
.pcopy:
    cmp rbx, r13
    jge .fin
    test ecx, ecx
    jz .loop
    mov al, [r14+rbx]
    mov [r15], al
    inc r15
    inc rbx
    dec ecx
    jmp .pcopy
.fin:
    mov rdi, nazbuf
    mov rsi, r15
    sub rsi, nazbuf
    call str_new
    mov rdi, rax
    call push_str
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  unneiro(s) / разнейро(s) -> обычный UTF-8 текст
; =====================================================================
b_unneiro:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    mov r13, [r12]
    lea r14, [r12+8]
    lea r15, [nazbuf]
    ; без маркера формата декодирование запрещено
    cmp r13, naz_marker_len
    jb .badmark
    mov rdi, r14
    lea rsi, [naz_marker]
    mov ecx, naz_marker_len
    repe cmpsb
    jne .badmark
    mov ebx, naz_marker_len
.loop:
    cmp rbx, r13
    jge .fin
    movzx eax, byte [r14+rbx]
    cmp al, 'n'
    jne .copy
    lea rcx, [rbx+1]
    cmp rcx, r13
    jge .copy
    movzx edi, byte [r14+rbx+1]
    call naz_glyph_index
    cmp rax, -1
    je .copy
    mov r10, rax
    add rbx, 2
    cmp r10, 25
    jbe .en_lower
    cmp r10, 58
    jbe .ru_lower
    cmp r10, 59
    je .upper
    cmp r10, 60
    je .space
    cmp r10, 61
    je .dot
    cmp r10, 62
    je .comma
    jmp .loop
.en_lower:
    mov eax, r10d
    add eax, 'a'
    mov [r15], al
    inc r15
    jmp .loop
.ru_lower:
    sub r10, 26
    lea rax, [ru_lo]
    mov ax, [rax+r10*2]
    mov [r15], ax
    add r15, 2
    jmp .loop
.upper:
    lea rcx, [rbx+1]
    cmp rcx, r13
    jge .loop
    movzx edi, byte [r14+rbx+1]
    call naz_glyph_index
    cmp rax, -1
    je .loop
    mov r10, rax
    add rbx, 2
    cmp r10, 25
    jbe .en_upper
    cmp r10, 58
    jbe .ru_upper
    jmp .loop
.en_upper:
    mov eax, r10d
    add eax, 'A'
    mov [r15], al
    inc r15
    jmp .loop
.ru_upper:
    sub r10, 26
    lea rax, [ru_up]
    mov ax, [rax+r10*2]
    mov [r15], ax
    add r15, 2
    jmp .loop
.space:
    mov byte [r15], ' '
    inc r15
    jmp .loop
.dot:
    mov byte [r15], '.'
    inc r15
    jmp .loop
.comma:
    mov byte [r15], ','
    inc r15
    jmp .loop
.copy:
    mov al, [r14+rbx]
    mov [r15], al
    inc r15
    inc rbx
    jmp .loop
.fin:
    mov rdi, nazbuf
    mov rsi, r15
    sub rsi, nazbuf
    call str_new
    mov rdi, rax
    call push_str
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.badmark:
    mov rdi, e_nazmark
    mov rsi, e_nazmark_len
    call die_lin
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  Часть v0.3: NAZ-исполнение, состояние, память, сеть
; =====================================================================

; write_full(rdi=fd, rsi=buf, rdx=len) -> rax = сколько записано
write_full:
    push rbx
    push r12
    push r13
    mov r12, rdi
    mov r13, rsi
    mov rbx, rdx
.loop:
    test rbx, rbx
    jz .done
    mov rdi, r12
    mov rsi, r13
    mov rdx, rbx
    mov rax, SYS_WRITE
    syscall
    test rax, rax
    jle .done
    add r13, rax
    sub rbx, rax
    jmp .loop
.done:
    pop r13
    pop r12
    pop rbx
    ret

; buf_cat(rdi=dst, rsi=src, rdx=len) -> rax = новый dst (конец после копии)
buf_cat:
    mov rcx, rdx
    rep movsb
    mov rax, rdi
    ret

; =====================================================================
;  naz_run(s) / нейро_выполнить(s) -> код выхода
;  Декодирует NAZ-текст, кладёт во временный .nr и запускает /proc/self/exe.
; =====================================================================
b_naz_run:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    call b_unneiro             ; NAZ -> обычная строка (на стеке)
    call pop_val
    cmp rax, TAG_STR
    jne .fail
    mov r12, rdx               ; декодированная строка
    lea rdi, [nazpath]
    lea rsi, [naz_prefix]
    mov ecx, naz_prefix_len
    rep movsb
    mov r13, rdi
    mov rax, SYS_GETPID
    syscall
    mov rdi, r13
    xor esi, esi
    call dec_put
    add r13, rax
    mov rdi, r13
    lea rsi, [naz_suffix]
    mov ecx, 4                 ; ".nr\0"
    rep movsb
    lea rdi, [nazpath]
    mov esi, 0x241
    mov edx, 420
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .fail
    mov r14d, eax
    mov edi, r14d
    lea rsi, [r12+8]
    mov rdx, [r12]
    call write_full
    mov edi, r14d
    mov rax, SYS_CLOSE
    syscall
    lea rax, [proc_self]
    mov [self_argv], rax
    lea rax, [nazpath]
    mov [self_argv+8], rax
    mov qword [self_argv+16], 0
    mov rax, SYS_FORK
    syscall
    test rax, rax
    js .unlink_fail
    jz .child
    mov rdi, rax
    lea rsi, [wait_status]
    xor edx, edx
    xor r10d, r10d
    mov rax, SYS_WAIT4
    syscall
    mov rbx, [wait_status]
    shr rbx, 8
    and rbx, 0xff
    lea rdi, [nazpath]
    mov rax, SYS_UNLINK
    syscall
    cvtsi2sd xmm0, rbx
    call push_num
    jmp .done
.child:
    lea rdi, [proc_self]
    lea rsi, [self_argv]
    mov rdx, [envp_ptr]
    mov rax, SYS_EXECVE
    syscall
    mov rax, SYS_EXIT
    mov edi, 127
    syscall
.unlink_fail:
    lea rdi, [nazpath]
    mov rax, SYS_UNLINK
    syscall
.fail:
    mov rax, 0xBFF0000000000000
    movq xmm0, rax
    call push_num
.done:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  naz_exec(s) / нейро_команда(s) -> код выхода /bin/sh -c
; =====================================================================
b_naz_exec:
    ARITY 1
    call b_unneiro
    jmp b_exec

; =====================================================================
;  dump("path") — сохранить rndstate, nvars и все переменные (NRS1)
;  Формат: "NRS1" | rndstate:u64 | nvars:u64 |
;          { namelen:u64, name, tag:u64, payload }...
;  payload: NUM -> bits:u64; MAT -> rows:u64,cols:u64,data; STR -> len:u64,bytes
; =====================================================================
b_dump:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    lea rdi, [r12+8]
    mov esi, 0x241
    mov edx, 420
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .openfail
    mov r13d, eax
    mov edi, r13d
    lea rsi, [nrs_magic]
    mov edx, 4
    call write_full
    mov edi, r13d
    lea rsi, [rndstate]
    mov edx, 8
    call write_full
    mov edi, r13d
    lea rsi, [nvars]
    mov edx, 8
    call write_full
    xor r14d, r14d
.varloop:
    cmp r14, [nvars]
    jge .fin
    mov rax, r14
    shl rax, 5
    lea r15, [vars]
    add r15, rax
    mov edi, r13d
    lea rsi, [r15+8]
    mov edx, 8
    call write_full
    mov edi, r13d
    mov rsi, [r15]
    mov rdx, [r15+8]
    call write_full
    mov edi, r13d
    lea rsi, [r15+16]
    mov edx, 8
    call write_full
    mov rax, [r15+16]
    cmp rax, TAG_NUM
    je .wnum
    cmp rax, TAG_MAT
    je .wmat
    cmp rax, TAG_STR
    je .wstr
    jmp .next
.wnum:
    mov edi, r13d
    lea rsi, [r15+24]
    mov edx, 8
    call write_full
    jmp .next
.wmat:
    mov rbx, [r15+24]
    mov edi, r13d
    mov rsi, rbx
    mov edx, 8
    call write_full
    mov edi, r13d
    lea rsi, [rbx+8]
    mov edx, 8
    call write_full
    mov rdx, [rbx]
    imul rdx, [rbx+8]
    shl rdx, 3
    mov edi, r13d
    lea rsi, [rbx+16]
    call write_full
    jmp .next
.wstr:
    mov rbx, [r15+24]
    mov edi, r13d
    mov rsi, rbx
    mov edx, 8
    call write_full
    mov edi, r13d
    lea rsi, [rbx+8]
    mov rdx, [rbx]
    call write_full
.next:
    inc r14
    jmp .varloop
.fin:
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
    movsd xmm0, [c_1]
    call push_num
    jmp .done
.openfail:
    mov rdi, e_badpath
    mov rsi, e_badpath_len
    call die_lin
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  restore("path") — восстановить состояние из NRS1, вернуть 1
; =====================================================================
b_restore:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx
    lea rdi, [r12+8]
    xor esi, esi
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .openfail
    mov r13d, eax
    mov edi, r13d
    lea rsi, [iobuf]
    mov edx, FILEBUFSZ
    mov rax, SYS_READ
    syscall
    test rax, rax
    js .openfail
    mov [io_len], rax
    mov edi, r13d
    mov rax, SYS_CLOSE
    syscall
    cmp qword [io_len], 20
    jl .badfmt
    lea r14, [iobuf]
    cmp dword [r14], 'NRS1'
    jne .badfmt
    mov rax, [r14+4]
    mov [rndstate], rax
    mov r15, [r14+12]          ; сколько переменных
    mov qword [nvars], 0
    add r14, 20
    xor ebx, ebx
.vloop:
    cmp rbx, r15
    jge .fin
    mov rcx, [r14]             ; namelen
    add r14, 8
    mov rdi, r14
    mov rsi, rcx
    add r14, rcx
    call str_new
    mov r10, rax               ; строка имени
    mov r11, [r14]             ; tag
    add r14, 8
    cmp r11, TAG_NUM
    je .rnum
    cmp r11, TAG_MAT
    je .rmat
    cmp r11, TAG_STR
    je .rstr
    jmp .badfmt
.rnum:
    mov rdx, [r14]
    add r14, 8
    jmp .store
.rmat:
    mov rdi, [r14]
    mov rsi, [r14+8]
    add r14, 16
    push r10
    push r11
    call mkmatrix
    mov rdx, rax
    pop r11
    pop r10
    mov rcx, [rdx]
    imul rcx, [rdx+8]
    lea rdi, [rdx+16]
    mov rsi, r14
    mov rax, rcx
    shl rax, 3
    add r14, rax
    rep movsq
    jmp .store
.rstr:
    mov rsi, [r14]
    add r14, 8
    mov rax, rsi
    add r14, rax
    push r10
    push r11
    mov rdi, r14
    sub rdi, rax
    call str_new
    mov rdx, rax
    pop r11
    pop r10
    jmp .store
.store:
    mov rdi, r10
    add rdi, 8
    mov rsi, [r10]
    mov rax, r11
    call var_set
    inc rbx
    jmp .vloop
.fin:
    movsd xmm0, [c_1]
    call push_num
    jmp .done
.openfail:
    mov rdi, e_badpath
    mov rsi, e_badpath_len
    call die_lin
.badfmt:
    mov rdi, e_badfmt
    mov rsi, e_badfmt_len
    call die_lin
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  tcp_connect(host, port) -> fd или -1
;  host: "localhost" или IPv4 a.b.c.d
; =====================================================================
b_dns_a:
    ARITY 1
    push rbx
    push r12
    push r13
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    lea rdi, [rdx+8]
    mov rsi, [rdx]
    call dns_resolve
    movsxd rax, eax
    cvtsi2sd xmm0, rax
    call push_num
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  DNS: резолвер A-записей (UDP, /etc/resolv.conf)
; =====================================================================
dns_get_ns:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov byte [dns_ns], 192
    mov byte [dns_ns+1], 168
    mov byte [dns_ns+2], 1
    mov byte [dns_ns+3], 1
    lea rdi, [resolvpath]
    xor esi, esi
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .done
    mov r12, rax
    mov rdi, rax
    lea rsi, [dnsconf]
    mov edx, 4095
    mov rax, SYS_READ
    syscall
    mov r13, rax
    mov rdi, r12
    mov rax, SYS_CLOSE
    syscall
    test r13, r13
    jle .done
    xor ebx, ebx
.line:
    cmp rbx, r13
    jge .done
    test rbx, rbx
    jz .check
    cmp byte [dnsconf+rbx-1], 10
    jne .nextline
.check:
    lea rax, [dnsconf]
    add rax, rbx
    lea r10, [dns_word]
    xor ecx, ecx
.cmp:
    cmp rcx, 10
    jge .found
    mov dl, [rax+rcx]
    cmp dl, [r10+rcx]
    jne .nextline
    inc rcx
    jmp .cmp
.found:
    add rbx, 10
.skip:
    cmp rbx, r13
    jge .done
    movzx eax, byte [dnsconf+rbx]
    cmp al, ' '
    je .skip1
    cmp al, 9
    jne .ip
.skip1:
    inc rbx
    jmp .skip
.ip:
    xor r14d, r14d
    xor r15d, r15d
.ipl:
    cmp rbx, r13
    jge .ipdone
    movzx eax, byte [dnsconf+rbx]
    cmp al, '.'
    je .ipdot
    cmp al, '0'
    jb .ipdone
    cmp al, '9'
    ja .ipdone
    sub eax, '0'
    imul r15d, r15d, 10
    add r15d, eax
    inc rbx
    jmp .ipl
.ipdot:
    cmp r14d, 3
    jge .ipdone
    lea r10, [dns_tmp]
    mov [r10+r14], r15b
    inc r14d
    xor r15d, r15d
    inc rbx
    jmp .ipl
.ipdone:
    cmp r14d, 3
    jne .nextline
    cmp r15d, 255
    ja .nextline
    lea r10, [dns_tmp]
    mov [r10+3], r15b
    mov eax, [dns_tmp]
    mov [dns_ns], eax
    jmp .done
.nextline:
    cmp rbx, r13
    jge .done
    cmp byte [dnsconf+rbx], 10
    je .nl
    inc rbx
    jmp .nextline
.nl:
    inc rbx
    jmp .line
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; dns_resolve(rdi=имя, rsi=длина) -> eax = IPv4 (4 байта) или -1
dns_resolve:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov r12, rdi
    mov r13, rsi
    test r13, r13
    jz .fail
    cmp r13, 253
    ja .fail
    call dns_get_ns
    lea rdi, [dnsbuf]
    xor eax, eax
    mov rcx, 64
    rep stosq
    mov byte [dnsbuf], 0x12
    mov byte [dnsbuf+1], 0x34
    mov byte [dnsbuf+2], 0x01
    mov byte [dnsbuf+5], 1
    lea r14, [dnsbuf+12]
    xor ebx, ebx
    xor r15d, r15d
.qloop:
    cmp rbx, r13
    jge .qend
    movzx eax, byte [r12+rbx]
    cmp al, '.'
    je .qdot
    test r15d, r15d
    jnz .qcopy
    mov r10, r14
    inc r14
.qcopy:
    mov [r14], al
    inc r14
    inc r15d
    lea rax, [dnsbuf+300]
    cmp r14, rax
    jae .fail
    inc rbx
    jmp .qloop
.qdot:
    test r15d, r15d
    jz .fail
    cmp r15d, 63
    ja .fail
    mov [r10], r15b
    xor r15d, r15d
    inc rbx
    jmp .qloop
.qend:
    test r15d, r15d
    jz .fail
    cmp r15d, 63
    ja .fail
    mov [r10], r15b
    mov byte [r14], 0
    inc r14
    mov word [r14], 0x0100
    mov word [r14+2], 0x0100
    add r14, 4
    lea r15, [dnsbuf]
    sub r14, r15
    mov rax, SYS_SOCKET
    mov edi, 2
    mov esi, 2
    xor edx, edx
    syscall
    test rax, rax
    js .esock
    mov r15, rax
    lea r10, [dns_tv]
    mov qword [r10], 3
    mov qword [r10+8], 0
    mov rdi, r15
    mov esi, 1
    mov edx, 20
    mov r8d, 16
    mov rax, SYS_SETSOCKOPT
    syscall
    lea rdi, [sockaddr]
    xor eax, eax
    mov rcx, 2
    rep stosq
    mov word [sockaddr], 2
    mov word [sockaddr+2], 0x3500
    mov eax, [dns_ns]
    mov [sockaddr+4], eax
    mov rdi, r15
    lea rsi, [sockaddr]
    mov edx, 16
    mov rax, SYS_CONNECT
    syscall
    test rax, rax
    js .econn
    mov rdi, r15
    lea rsi, [dnsbuf]
    mov rdx, r14
    mov rax, SYS_WRITE
    syscall
    test rax, rax
    jle .ewrite
    mov rdi, r15
    lea rsi, [dnsbuf]
    mov edx, 512
    mov rax, SYS_READ
    syscall
    mov r13, rax
    mov rdi, r15
    mov rax, SYS_CLOSE
    syscall
    test r13, r13
    jle .eread
    cmp r13, 12
    jl .ehdr
    cmp byte [dnsbuf], 0x12
    jne .ehdr
    cmp byte [dnsbuf+1], 0x34
    jne .ehdr
    movzx eax, byte [dnsbuf+3]
    and eax, 0x0F
    jnz .ercode
    movzx r15d, byte [dnsbuf+6]
    shl r15d, 8
    movzx eax, byte [dnsbuf+7]
    or r15d, eax
    test r15d, r15d
    jz .eans
    movzx r14d, byte [dnsbuf+4]
    shl r14d, 8
    movzx eax, byte [dnsbuf+5]
    or r14d, eax
    lea rbx, [dnsbuf+12]
.skipq:
    test r14d, r14d
    jz .answers
    call dns_skipname
    add rbx, 4
    dec r14d
    jmp .skipq
.answers:
    test r15d, r15d
    jz .eans
    call dns_skipname
    cmp rbx, r13
    jae .eparse
    movzx eax, byte [dnsbuf+rbx]
    shl eax, 8
    movzx ecx, byte [dnsbuf+rbx+1]
    or eax, ecx
    movzx edx, byte [dnsbuf+rbx+8]
    shl edx, 8
    movzx ecx, byte [dnsbuf+rbx+9]
    or edx, ecx
    cmp eax, 1
    jne .nextans
    cmp edx, 4
    jne .nextans
    add rbx, 10
    lea rax, [dnsbuf]
    add rax, rbx
    mov eax, [rax]
    jmp .ok
.nextans:
    add rbx, 10
    add rbx, rdx
    dec r15d
    jmp .answers
.esock:
    mov eax, -2
    jmp .ok
.econn:
    mov eax, -3
    jmp .closeok
.ewrite:
    mov eax, -4
    jmp .closeok
.eread:
    mov eax, -5
    jmp .ok
.ehdr:
    mov eax, -6
    jmp .ok
.ercode:
    mov eax, -7
    jmp .ok
.eans:
    mov eax, -8
    jmp .ok
.eparse:
    mov rax, rbx
    lea rcx, [dnsbuf]
    sub rax, rcx
    imul eax, eax, 1000
    add eax, r13d
    add eax, 100000
    neg eax
    jmp .ok
.closeok:
    push rax
    mov rdi, r15
    mov rax, SYS_CLOSE
    syscall
    pop rax
    jmp .ok
.fail:
    mov eax, -1
.ok:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

dns_skipname:
.l:
    cmp rbx, r13
    jae .done
    movzx eax, byte [dnsbuf+rbx]
    test al, al
    jz .zero
    mov ecx, eax
    and ecx, 0xC0
    cmp ecx, 0xC0
    je .ptr
    inc rbx
    add rbx, rax
    jmp .l
.zero:
    inc rbx
    ret
.ptr:
    add rbx, 2
.done:
    ret

b_tcp_connect:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_num
    cvttsd2si r14, xmm0        ; port
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; host {len, bytes}
    lea rdi, [sockaddr]
    xor eax, eax
    mov rcx, 2
    rep stosq
    mov word [sockaddr], 2     ; AF_INET
    mov eax, r14d
    rol ax, 8                  ; htons(port)
    mov [sockaddr+2], ax
    mov byte [sockaddr+4], 127
    mov byte [sockaddr+5], 0
    mov byte [sockaddr+6], 0
    mov byte [sockaddr+7], 1
    lea rdi, [r12+8]
    mov rsi, [r12]
    lea rdx, [net_localhost]
    mov rcx, net_localhost_len
    call name_eq
    test rax, rax
    jnz .resolved
    mov r13, [r12]             ; len
    lea r12, [r12+8]           ; bytes
    test r13, r13
    jz .fail
    movzx eax, byte [r12]
    sub eax, '0'
    cmp eax, 9
    ja .dns
    xor ebx, ebx               ; индекс
    xor ecx, ecx               ; октет
    xor edx, edx               ; значение
.parse:
    cmp rbx, r13
    jge .parsed
    movzx eax, byte [r12+rbx]
    cmp al, '.'
    je .dot
    sub eax, '0'
    cmp eax, 9
    ja .parsed
    imul edx, edx, 10
    add edx, eax
    inc rbx
    jmp .parse
.dot:
    cmp ecx, 3
    jge .parsed
    lea r10, [sockaddr+4]
    mov [r10+rcx], dl
    inc ecx
    xor edx, edx
    inc rbx
    jmp .parse
.parsed:
    cmp ecx, 3
    jge .resolved
    lea r10, [sockaddr+4]
    mov [r10+rcx], dl
.dns:
    mov rdi, r12
    mov rsi, r13
    call dns_resolve
    cmp eax, -1
    je .fail
    mov [sockaddr+4], eax
    jmp .resolved
.resolved:
    mov rax, SYS_SOCKET
    mov edi, 2
    mov esi, 1
    xor edx, edx
    syscall
    test rax, rax
    js .fail
    mov ebx, eax
    mov rdi, rax
    lea rsi, [sockaddr]
    mov edx, 16
    mov rax, SYS_CONNECT
    syscall
    test rax, rax
    js .connfail
    cvtsi2sd xmm0, ebx
    call push_num
    jmp .done
.connfail:
    mov edi, ebx
    mov rax, SYS_CLOSE
    syscall
.fail:
    mov rax, 0xBFF0000000000000
    movq xmm0, rax
    call push_num
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  tcp_send(fd, s) -> число отправленных байт (или <0)
; =====================================================================
b_tcp_send:
    ARITY 2
    push rbx
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov rbx, rdx
    call pop_num
    cvttsd2si rdi, xmm0
    lea rsi, [rbx+8]
    mov rdx, [rbx]
    mov rax, SYS_WRITE
    syscall
    cvtsi2sd xmm0, rax
    call push_num
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  tcp_recv(fd, max) -> строка (читает до EOF или max байт)
; =====================================================================
b_tcp_recv:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    call pop_num
    cvttsd2si r12, xmm0        ; max
    test r12, r12
    jg .maxok
    mov r12, 1
.maxok:
    cmp r12, FILEBUFSZ
    jbe .capok
    mov r12, FILEBUFSZ
.capok:
    call pop_num
    cvttsd2si rbx, xmm0        ; fd
    xor r13d, r13d             ; всего
.loop:
    cmp r13, r12
    jge .fin
    mov rdi, rbx
    lea rsi, [netbuf]
    add rsi, r13
    mov rdx, r12
    sub rdx, r13
    mov rax, SYS_READ
    syscall
    test rax, rax
    jle .fin
    add r13, rax
    jmp .loop
.fin:
    lea rdi, [netbuf]
    mov rsi, r13
    call str_new
    mov rdi, rax
    call push_str
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  tcp_close(fd) -> 1
; =====================================================================
b_tcp_close:
    ARITY 1
    call pop_num
    cvttsd2si rdi, xmm0
    mov rax, SYS_CLOSE
    syscall
    movsd xmm0, [c_1]
    call push_num
    ret

; =====================================================================
;  tcp_listen(port) -> fd слушающего сокета на 127.0.0.1 (или -1)
;  SO_REUSEADDR, backlog 8; только loopback (проект: IPv4, без TLS)
; =====================================================================
b_tcp_listen:
    ARITY 1
    push rbx
    push r12
    call pop_num
    cvttsd2si r12, xmm0        ; port
    mov rax, SYS_SOCKET
    mov edi, 2                 ; AF_INET
    mov esi, 1                 ; SOCK_STREAM
    xor edx, edx
    syscall
    test rax, rax
    js .fail
    mov rbx, rax               ; fd
    mov dword [net_optval], 1
    mov rdi, rbx
    mov esi, 1                 ; SOL_SOCKET
    mov edx, 2                 ; SO_REUSEADDR
    lea r10, [net_optval]
    mov r8d, 4
    mov rax, SYS_SETSOCKOPT
    syscall
    lea rdi, [sockaddr]
    xor eax, eax
    mov rcx, 2
    rep stosq
    mov word [sockaddr], 2     ; AF_INET
    mov eax, r12d
    rol ax, 8                  ; htons(port)
    mov [sockaddr+2], ax
    mov byte [sockaddr+4], 127
    mov byte [sockaddr+5], 0
    mov byte [sockaddr+6], 0
    mov byte [sockaddr+7], 1
    mov rdi, rbx
    lea rsi, [sockaddr]
    mov edx, 16
    mov rax, SYS_BIND
    syscall
    test rax, rax
    js .connfail
    mov rdi, rbx
    mov esi, 8
    mov rax, SYS_LISTEN
    syscall
    test rax, rax
    js .connfail
    cvtsi2sd xmm0, rbx
    call push_num
    jmp .done
.connfail:
    mov rdi, rbx
    mov rax, SYS_CLOSE
    syscall
.fail:
    mov rax, 0xBFF0000000000000
    movq xmm0, rax
    call push_num
.done:
    pop r12
    pop rbx
    ret

; =====================================================================
;  tcp_accept(fd) -> fd клиента (блокирует до подключения; или -1)
; =====================================================================
b_tcp_accept:
    ARITY 1
    call pop_num
    cvttsd2si rdi, xmm0
    xor esi, esi
    xor edx, edx
    mov rax, SYS_ACCEPT
    syscall
    test rax, rax
    jns .ok
    mov rax, -1
.ok:
    cvtsi2sd xmm0, rax
    call push_num
    ret

; =====================================================================
;  json_escape(s) -> строка, готовая для вставки в JSON как "..."
;  Экранирует " \ и управляющие <0x20 (\n \r \t \b \f, прочие \u00XX).
;  UTF-8 байты >=0x20 проходят как есть. Линейное время, арена строк.
; =====================================================================
b_json_escape:
    ARITY 1
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; {len, bytes}
    mov r13, [r12]             ; len
    lea r14, [r12+8]           ; bytes
    ; резерв худшего случая: 6*len + 9 (заголовок 8 + терминатор 1)
    mov r15, r13
    imul r15, r15, 6
    add r15, 9
    mov rbx, [str_arena_ptr]
    test rbx, rbx
    jnz .have
    mov rdi, STRARENA
    call str_chunk_new
    mov rbx, [str_arena_ptr]
.have:
    mov rax, [str_used]
    mov rdx, rax
    add rdx, r15
    cmp rdx, [str_arena_cap]
    jbe .fit
    mov rdi, r15
    call str_chunk_new
    mov rbx, [str_arena_ptr]
    xor eax, eax
    mov [str_used], rax
.fit:
    lea r10, [rbx+rax]         ; объект
    lea r8, [r10+8]            ; курсор записи
    xor ecx, ecx               ; i
.loop:
    cmp rcx, r13
    jge .fin
    movzx eax, byte [r14+rcx]
    inc rcx
    cmp al, '"'
    je .esc2
    cmp al, '\'
    je .esc2
    cmp al, 10
    je .escn
    cmp al, 13
    je .escr
    cmp al, 9
    je .esct
    cmp al, 8
    je .escb
    cmp al, 12
    je .escf
    cmp al, 32
    jb .escu
    mov [r8], al
    inc r8
    jmp .loop
.esc2:
    mov byte [r8], '\'
    mov [r8+1], al
    add r8, 2
    jmp .loop
.escn:
    mov byte [r8], '\'
    mov byte [r8+1], 'n'
    add r8, 2
    jmp .loop
.escr:
    mov byte [r8], '\'
    mov byte [r8+1], 'r'
    add r8, 2
    jmp .loop
.esct:
    mov byte [r8], '\'
    mov byte [r8+1], 't'
    add r8, 2
    jmp .loop
.escb:
    mov byte [r8], '\'
    mov byte [r8+1], 'b'
    add r8, 2
    jmp .loop
.escf:
    mov byte [r8], '\'
    mov byte [r8+1], 'f'
    add r8, 2
    jmp .loop
.escu:
    mov byte [r8], '\'
    mov byte [r8+1], 'u'
    mov byte [r8+2], '0'
    mov byte [r8+3], '0'
    lea r9, [json_hex]
    mov edx, eax
    shr edx, 4
    and edx, 15
    mov dl, [r9+rdx]
    mov [r8+4], dl
    and eax, 15
    mov al, [r9+rax]
    mov [r8+5], al
    add r8, 6
    jmp .loop
.fin:
    mov byte [r8], 0
    lea rax, [r8+1]
    sub rax, rbx
    mov [str_used], rax
    mov rax, r8
    sub rax, r10
    sub rax, 8
    mov [r10], rax             ; фактическая длина
    mov rdi, r10
    call push_str
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  json_get(s, key) -> строковое значение поля "key" из JSON-объекта.
;  Ищет "key" : "..." (пробелы между токенами допустимы), разэкранирует
;  \" \\ \/ \b \f \n \r \t \uXXXX (суррогатные пары -> UTF-8, одиночные
;  суррогаты -> U+FFFD). Нестроковые значения/отсутствие ключа -> "".
;  Упрощённый извлекатель (не полный JSON-парсер), линейное время.
; =====================================================================
b_json_get:
    ARITY 2
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; key {len, bytes}
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r13, rdx               ; s {len, bytes}
    mov r14, [r13]             ; slen
    lea r13, [r13+8]           ; s bytes
    mov r15, [r12]             ; keylen
    lea r12, [r12+8]           ; key bytes
    lea r10, [r13+r14]         ; end
    mov rsi, r13               ; сканер
.search:
    cmp rsi, r10
    jge .empty
    cmp byte [rsi], '"'
    jne .next
    lea rax, [rsi+1]           ; начало key в тексте
    lea rdx, [rax+r15]         ; позиция закрывающей кавычки
    cmp rdx, r10
    jge .next
    xor ecx, ecx
.kcmp:
    cmp rcx, r15
    jge .kmatch
    mov r8b, [rax+rcx]
    cmp r8b, [r12+rcx]
    jne .next
    inc rcx
    jmp .kcmp
.kmatch:
    cmp byte [rdx], '"'
    jne .next
    lea rsi, [rdx+1]
.ws1:
    cmp rsi, r10
    jge .empty
    movzx eax, byte [rsi]
    cmp al, 32
    je .ws1adv
    cmp al, 9
    je .ws1adv
    cmp al, 10
    je .ws1adv
    cmp al, 13
    je .ws1adv
    jmp .colon
.ws1adv:
    inc rsi
    jmp .ws1
.colon:
    cmp al, ':'
    jne .next
    inc rsi
.ws2:
    cmp rsi, r10
    jge .empty
    movzx eax, byte [rsi]
    cmp al, 32
    je .ws2adv
    cmp al, 9
    je .ws2adv
    cmp al, 10
    je .ws2adv
    cmp al, 13
    je .ws2adv
    jmp .openq
.ws2adv:
    inc rsi
    jmp .ws2
.openq:
    cmp al, '"'
    jne .empty                 ; нестроковое значение
    inc rsi                    ; начало содержимого
    mov rbx, r10               ; end -> callee-saved
    mov r12, rsi               ; read ptr (str_chunk_new портит rsi)
    ; резерв: slen + 9 (разэкранирование не длиннее входа)
    mov r15, r14
    add r15, 9
    mov r10, [str_arena_ptr]
    test r10, r10
    jnz .have
    mov rdi, STRARENA
    call str_chunk_new
    mov r10, [str_arena_ptr]
.have:
    mov rax, [str_used]
    mov rdx, rax
    add rdx, r15
    cmp rdx, [str_arena_cap]
    jbe .fit
    mov rdi, r15
    call str_chunk_new
    mov r10, [str_arena_ptr]
    xor eax, eax
    mov [str_used], rax
.fit:
    lea r9, [r10+rax]          ; объект
    lea r8, [r9+8]             ; курсор записи
    mov rsi, r12               ; восстановить read ptr
.ploop:
    cmp rsi, rbx
    jge .fin
    movzx eax, byte [rsi]
    inc rsi
    cmp al, '"'
    je .fin
    cmp al, '\'
    jne .plain
    cmp rsi, rbx
    jge .fin
    movzx eax, byte [rsi]
    inc rsi
    cmp al, 'n'
    je .en
    cmp al, 't'
    je .et
    cmp al, 'r'
    je .er
    cmp al, 'b'
    je .eb
    cmp al, 'f'
    je .ef
    cmp al, 'u'
    je .eu
    jmp .plain                 ; \" \\ \/ и прочие -> литерал
.en:
    mov eax, 10
    jmp .plain
.et:
    mov eax, 9
    jmp .plain
.er:
    mov eax, 13
    jmp .plain
.eb:
    mov eax, 8
    jmp .plain
.ef:
    mov eax, 12
    jmp .plain
.eu:
    lea rax, [rsi+4]
    cmp rax, rbx
    jg .ploop                  ; хвост без 4 цифр -> пропустить
    xor edx, edx               ; код
    xor ecx, ecx
.h4:
    movzx eax, byte [rsi+rcx]
    cmp al, '0'
    jb .badu
    cmp al, '9'
    jbe .dig
    cmp al, 'a'
    jb .upper
    cmp al, 'f'
    jbe .lower
.upper:
    cmp al, 'A'
    jb .badu
    cmp al, 'F'
    ja .badu
    sub al, 'A'-10
    jmp .acc
.lower:
    sub al, 'a'-10
    jmp .acc
.dig:
    sub al, '0'
.acc:
    shl edx, 4
    or edx, eax
    inc rcx
    cmp rcx, 4
    jl .h4
    add rsi, 4
    cmp edx, 0xD800
    jb .emitcp
    cmp edx, 0xDBFF
    ja .lone
    ; старший суррогат: попробовать пару \uDC00..\uDFFF
    mov r15d, edx              ; hi
    lea rax, [rsi+6]
    cmp rax, rbx
    jg .repl
    cmp byte [rsi], '\'
    jne .repl
    cmp byte [rsi+1], 'u'
    jne .repl
    lea rdi, [rsi+2]
    xor edx, edx
    xor ecx, ecx
.h4b:
    movzx eax, byte [rdi+rcx]
    cmp al, '0'
    jb .repl
    cmp al, '9'
    jbe .digb
    cmp al, 'a'
    jb .upperb
    cmp al, 'f'
    jbe .lowerb
.upperb:
    cmp al, 'A'
    jb .repl
    cmp al, 'F'
    ja .repl
    sub al, 'A'-10
    jmp .accb
.lowerb:
    sub al, 'a'-10
    jmp .accb
.digb:
    sub al, '0'
.accb:
    shl edx, 4
    or edx, eax
    inc rcx
    cmp rcx, 4
    jl .h4b
    cmp edx, 0xDC00
    jb .repl
    cmp edx, 0xDFFF
    ja .repl
    sub r15d, 0xD800
    shl r15d, 10
    sub edx, 0xDC00
    add edx, r15d
    add edx, 0x10000
    add rsi, 6
    jmp .emitcp
.lone:
    cmp edx, 0xDFFF
    jbe .repl                  ; одиночный младший суррогат
    jmp .emitcp
.repl:
    mov edx, 0xFFFD
.emitcp:
    cmp edx, 0x80
    jb .u1
    cmp edx, 0x800
    jb .u2
    cmp edx, 0x10000
    jb .u3
    mov eax, edx
    shr eax, 18
    or eax, 0xF0
    mov [r8], al
    mov eax, edx
    shr eax, 12
    and eax, 0x3F
    or eax, 0x80
    mov [r8+1], al
    mov eax, edx
    shr eax, 6
    and eax, 0x3F
    or eax, 0x80
    mov [r8+2], al
    mov eax, edx
    and eax, 0x3F
    or eax, 0x80
    mov [r8+3], al
    add r8, 4
    jmp .ploop
.u3:
    mov eax, edx
    shr eax, 12
    or eax, 0xE0
    mov [r8], al
    mov eax, edx
    shr eax, 6
    and eax, 0x3F
    or eax, 0x80
    mov [r8+1], al
    mov eax, edx
    and eax, 0x3F
    or eax, 0x80
    mov [r8+2], al
    add r8, 3
    jmp .ploop
.u2:
    mov eax, edx
    shr eax, 6
    or eax, 0xC0
    mov [r8], al
    mov eax, edx
    and eax, 0x3F
    or eax, 0x80
    mov [r8+1], al
    add r8, 2
    jmp .ploop
.u1:
    mov [r8], dl
    inc r8
    jmp .ploop
.badu:
    jmp .ploop                 ; некорректный \u -> пропустить
.plain:
    mov [r8], al
    inc r8
    jmp .ploop
.fin:
    mov byte [r8], 0
    lea rax, [r8+1]
    sub rax, r10
    mov [str_used], rax
    mov rax, r8
    sub rax, r9
    sub rax, 8
    mov [r9], rax
    mov rdi, r9
    call push_str
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.empty:
    lea rdi, [json_hex]
    xor esi, esi
    call str_new
    mov rdi, rax
    call push_str
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.next:
    inc rsi
    jmp .search
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin

; =====================================================================
;  http_post(host, port, path, body) -> ответ сервера (строка)
; =====================================================================
b_http_post:
    ARITY 4
    push rbx
    push r12
    push r13
    push r14
    push r15
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r15, rdx               ; body
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r14, rdx               ; path
    call pop_num
    cvttsd2si r13, xmm0        ; port
    call pop_val
    cmp rax, TAG_STR
    jne .needstr
    mov r12, rdx               ; host
    mov rdi, TAG_STR
    mov rsi, r12
    call push_tv
    cvtsi2sd xmm0, r13
    call push_num
    mov qword [cb_argc], 2
    call b_tcp_connect
    call pop_val
    cmp rax, TAG_NUM
    jne .fail
    cvttsd2si rbx, xmm0
    test rbx, rbx
    js .fail
    lea r11, [reqbuf]
    lea rsi, [http_post_hdr]
    mov edx, http_post_hdr_len
    mov rdi, r11
    call buf_cat
    mov r11, rax
    lea rsi, [r14+8]
    mov rdx, [r14]
    mov rdi, r11
    call buf_cat
    mov r11, rax
    lea rsi, [http_host_hdr]
    mov edx, http_host_hdr_len
    mov rdi, r11
    call buf_cat
    mov r11, rax
    lea rsi, [r12+8]
    mov rdx, [r12]
    mov rdi, r11
    call buf_cat
    mov r11, rax
    lea rsi, [http_ctype_hdr]
    mov edx, http_ctype_hdr_len
    mov rdi, r11
    call buf_cat
    mov r11, rax
    mov rdi, tmpdec
    mov rax, [r15]
    xor esi, esi
    call dec_put
    mov rdx, rax
    lea rsi, [tmpdec]
    mov rdi, r11
    call buf_cat
    mov r11, rax
    lea rsi, [http_end_hdr]
    mov edx, http_end_hdr_len
    mov rdi, r11
    call buf_cat
    mov r11, rax
    lea rsi, [r15+8]
    mov rdx, [r15]
    mov rdi, r11
    call buf_cat
    mov r11, rax
    mov rdx, r11
    lea rax, [reqbuf]
    sub rdx, rax               ; длина запроса
    mov edi, ebx
    lea rsi, [reqbuf]
    call write_full
    xor r12d, r12d             ; всего принято (host больше не нужен)
.recv:
    cmp r12, FILEBUFSZ
    jae .recvdone
    mov rdi, rbx
    lea rsi, [netbuf]
    add rsi, r12
    mov rdx, FILEBUFSZ
    sub rdx, r12
    mov rax, SYS_READ
    syscall
    test rax, rax
    jle .recvdone
    add r12, rax
    jmp .recv
.recvdone:
    mov edi, ebx
    mov rax, SYS_CLOSE
    syscall
    lea rdi, [netbuf]
    mov rsi, r12
    call str_new
    mov rdi, rax
    call push_str
    jmp .done
.needstr:
    mov rdi, e_needstr
    mov rsi, e_needstr_len
    call die_lin
.fail:
    lea rdi, [netbuf]
    xor esi, esi
    call str_new
    mov rdi, rax
    call push_str
    jmp .done
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  v0.5 R0: ресурсы машины
;  ncpu()      -> N = min(A, Q), A = биты sched_getaffinity,
;                 Q = квота cgroup (v2 cpu.max, иначе v1), иначе Q = A
;  cpuinfo()   -> "affinity=A cgroup=Q effective=N avx2=0|1 freq_ghz=X.X"
; =====================================================================

; --- read_small_file(rdi = путь) -> rax = прочитано (0 при ошибке) ---
;     читает до 127 байт в cg_buf, ставит NUL в конце
read_small_file:
    push rbx
    push r12
    mov r12, rdi
    xor esi, esi               ; O_RDONLY
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .fail
    mov ebx, eax
    mov edi, ebx
    lea rsi, [cg_buf]
    mov rdx, 127
    mov rax, SYS_READ
    syscall
    mov r12, rax
    mov edi, ebx
    mov rax, SYS_CLOSE
    syscall
    test r12, r12
    jle .fail
    lea rdi, [cg_buf]
    mov byte [rdi + r12], 0
    mov rax, r12
    pop r12
    pop rbx
    ret
.fail:
    xor eax, eax
    pop r12
    pop rbx
    ret

; --- parse_u64(rdi) -> rax = число, rdi = после цифр; пропускает пробелы ---
parse_u64:
    xor eax, eax
.skip:
    movzx ecx, byte [rdi]
    cmp cl, ' '
    je .adv
    cmp cl, 9
    je .adv
    cmp cl, 10
    je .adv
    cmp cl, 13
    je .adv
    jmp .digits
.adv:
    inc rdi
    jmp .skip
.digits:
    movzx ecx, byte [rdi]
    sub ecx, '0'
    cmp ecx, 9
    ja .done
    imul rax, rax, 10
    add rax, rcx
    inc rdi
    jmp .digits
.done:
    ret

; --- cpu_read_freq: первое "cpu MHz" из /proc/cpuinfo -> cpu_freq_tenths ---
;     X.X ГГц = round(MHz/100)/10, хранится как десятые доли ГГц
cpu_read_freq:
    push rbx
    push r12
    push r13
    mov qword [cpu_freq_tenths], 0
    lea rdi, [proc_cpuinfo_path]
    xor esi, esi
    xor edx, edx
    mov rax, SYS_OPEN
    syscall
    test rax, rax
    js .done
    mov ebx, eax
    mov edi, ebx
    lea rsi, [iobuf]
    mov rdx, FILEBUFSZ
    mov rax, SYS_READ
    syscall
    mov r13, rax
    mov edi, ebx
    mov rax, SYS_CLOSE
    syscall
    test r13, r13
    jle .done
    lea r12, [iobuf]
    sub r13, 7
    js .done
    xor ebx, ebx
.scan:
    cmp byte [r12+rbx], 'c'
    jne .next
    cmp byte [r12+rbx+1], 'p'
    jne .next
    cmp byte [r12+rbx+2], 'u'
    jne .next
    cmp byte [r12+rbx+3], ' '
    jne .next
    cmp byte [r12+rbx+4], 'M'
    jne .next
    cmp byte [r12+rbx+5], 'H'
    jne .next
    cmp byte [r12+rbx+6], 'z'
    jne .next
    lea rdi, [r12+rbx+7]
.findcolon:
    cmp byte [rdi], ':'
    je .aftercolon
    cmp byte [rdi], 10
    je .next
    inc rdi
    jmp .findcolon
.aftercolon:
    inc rdi
    call parse_u64             ; rax = MHz
    add rax, 50                ; округление до 0.1 ГГц
    xor edx, edx
    mov rcx, 100
    div rcx
    mov [cpu_freq_tenths], rax
    jmp .done
.next:
    inc rbx
    cmp rbx, r13
    jl .scan
.done:
    pop r13
    pop r12
    pop rbx
    ret

; --- cgroup_v2_path -> rax = путь в cg_path или 0 ---
;     строка /proc/self/cgroup "0::/user.slice/..."; путь "/" -> корень
cgroup_v2_path:
    lea rdi, [proc_self_cgroup_path]
    call read_small_file
    test rax, rax
    jz .fail
    lea rsi, [cg_buf]
.scan:
    mov al, [rsi]
    test al, al
    jz .fail
    cmp al, '0'
    jne .nextline
    cmp byte [rsi+1], ':'
    jne .nextline
    cmp byte [rsi+2], ':'
    jne .nextline
    lea rdx, [rsi+3]
    jmp .build
.nextline:
    cmp al, 10
    je .adv
    inc rsi
    jmp .scan
.adv:
    inc rsi
    jmp .scan
.build:
    mov rsi, rdx
.findend:
    mov al, [rsi]
    cmp al, 10
    je .end
    test al, al
    jz .end
    inc rsi
    jmp .findend
.end:
    lea rdi, [cg_path]
    lea r8, [cgroup_mount]
.copy_mount:
    mov al, [r8]
    test al, al
    jz .mount_done
    mov [rdi], al
    inc rdi
    inc r8
    jmp .copy_mount
.mount_done:
    cmp byte [rdx], '/'
    jne .copy_rel
    lea rax, [rdx+1]
    cmp rax, rsi
    je .suffix                ; относительный путь "/" — уже корень
.copy_rel:
    cmp rdx, rsi
    je .suffix
    mov al, [rdx]
    mov [rdi], al
    inc rdx
    inc rdi
    jmp .copy_rel
.suffix:
    lea r8, [cgv2_suffix]
.copy_suf:
    mov al, [r8]
    mov [rdi], al
    inc rdi
    inc r8
    test al, al
    jnz .copy_suf
    lea rax, [cg_path]
    ret
.fail:
    xor eax, eax
    ret

; --- cpu_detect: заполнить cpu_aff/cpu_quota/cpu_eff/cpu_freq_tenths ---
cpu_detect:
    cmp qword [cpu_valid], 0
    jne .ret
    push rbx
    push r12
    push r13
    push r14
    push r15
    ; --- A = popcount(sched_getaffinity(0, 128, aff_mask)) ---
    mov edi, 0
    mov esi, 128
    lea rdx, [aff_mask]
    mov eax, SYS_GETAFFINITY
    syscall
    test rax, rax
    js .a_fail
    xor r12, r12
    xor ecx, ecx
.a_qword:
    mov rax, [aff_mask + rcx*8]
.a_bit:
    test rax, rax
    jz .a_next
    mov rdx, rax
    dec rdx
    and rax, rdx               ; снять младший установленный бит
    inc r12
    jmp .a_bit
.a_next:
    inc rcx
    cmp rcx, 16                ; 128 байт = 1024 бита
    jl .a_qword
    test r12, r12
    jnz .a_ok
.a_fail:
    mov r12, 1
.a_ok:
    mov [cpu_aff], r12
    mov r13, r12               ; Q = A по умолчанию
    ; --- cgroup v2: путь через /proc/self/cgroup, иначе корень ---
    call cgroup_v2_path
    test rax, rax
    jz .v2_root
    mov rdi, rax
    call read_small_file
    test rax, rax
    jnz .v2_got
.v2_root:
    lea rdi, [cgv2_path]
    call read_small_file
    test rax, rax
    jz .try_v1
.v2_got:
    lea rdi, [cg_buf]
    cmp byte [rdi], 'm'        ; "max <period>" -> Q = A
    je .q_ready
    call parse_u64             ; quota
    mov rbx, rax
    call parse_u64             ; period
    mov rcx, rax
    test rbx, rbx
    jz .q_one
    test rcx, rcx
    jz .q_one
    mov rax, rbx
    add rax, rcx
    dec rax
    xor edx, edx
    div rcx                    ; ceil(quota/period)
    test rax, rax
    jnz .q_set
.q_one:
    mov rax, 1
.q_set:
    mov r13, rax
    jmp .q_ready
.try_v1:
    ; --- cgroup v1: cpu.cfs_quota_us / cpu.cfs_period_us ---
    lea rdi, [cgv1_quota_path]
    call read_small_file
    test rax, rax
    jz .q_ready
    lea rdi, [cg_buf]
    call parse_u64
    mov rbx, rax
    cmp rbx, 0
    jle .q_ready               ; quota <= 0 -> Q = A
    lea rdi, [cgv1_period_path]
    call read_small_file
    test rax, rax
    jz .v1_one
    lea rdi, [cg_buf]
    call parse_u64
    mov rcx, rax
    test rcx, rcx
    jz .v1_one
    mov rax, rbx
    add rax, rcx
    dec rax
    xor edx, edx
    div rcx
    test rax, rax
    jnz .v1_set
.v1_one:
    mov rax, 1
.v1_set:
    mov r13, rax
.q_ready:
    test r13, r13
    jnz .q_ok
    mov r13, 1
.q_ok:
    mov [cpu_quota], r13
    mov rax, r12
    cmp rax, r13
    jle .n_ok
    mov rax, r13
.n_ok:
    mov rcx, [ncpu_cap]        ; NEIRO_NCPU: ограничение сверху
    test rcx, rcx
    jz .n_cap_done
    cmp rax, rcx
    jle .n_cap_done
    mov rax, rcx
.n_cap_done:
    cmp rax, MAXCPU            ; предел реализации (массивы pid/стеков)
    jle .n_maxcpu_ok
    mov rax, MAXCPU
.n_maxcpu_ok:
    test rax, rax
    jnz .n_set
    mov rax, 1
.n_set:
    mov [cpu_eff], rax
    call cpu_read_freq
    mov qword [cpu_valid], 1
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
.ret:
    ret

; --- put_lit: rbx = dest, rsi = src, rcx = len; rbx двигается вперёд ---
put_lit:
    push rdi
    mov rdi, rbx
    rep movsb
    mov rbx, rdi
    pop rdi
    ret

; --- put_num: rax = число; пишет десятичное в [rbx], rbx двигается ---
put_num:
    mov rdi, rbx
    xor esi, esi
    call dec_put
    add rbx, rax
    ret

; --- cpuinfo_build -> rax = длина, строка в cpu_str ---
cpuinfo_build:
    push rbx
    call cpu_detect
    lea rbx, [cpu_str]
    lea rsi, [ci_aff]
    mov rcx, ci_aff_len
    call put_lit
    mov rax, [cpu_aff]
    call put_num
    lea rsi, [ci_cg]
    mov rcx, ci_cg_len
    call put_lit
    mov rax, [cpu_quota]
    call put_num
    lea rsi, [ci_eff]
    mov rcx, ci_eff_len
    call put_lit
    mov rax, [cpu_eff]
    call put_num
    lea rsi, [ci_avx]
    mov rcx, ci_avx_len
    call put_lit
    xor eax, eax
    cmp byte [has_avx2], 0
    je .avx
    mov eax, 1
.avx:
    call put_num
    lea rsi, [ci_freq]
    mov rcx, ci_freq_len
    call put_lit
    mov rax, [cpu_freq_tenths]
    xor edx, edx
    mov rcx, 10
    div rcx                    ; rax = целые ГГц, rdx = десятые
    push rdx
    call put_num
    pop rax
    mov byte [rbx], '.'
    inc rbx
    add al, '0'
    mov [rbx], al
    inc rbx
    lea rax, [cpu_str]
    mov rcx, rbx
    sub rcx, rax
    mov rax, rcx
    pop rbx
    ret

; --- ncpu() -> число ---
b_ncpu:
    ARITY 0
    call cpu_detect
    mov rax, [cpu_eff]
    cvtsi2sd xmm0, rax
    call push_num
    ret

; --- cpuinfo() -> строка ---
b_cpuinfo:
    ARITY 0
    push rbx
    call cpuinfo_build
    lea rdi, [cpu_str]
    mov rsi, rax
    call str_new
    mov rdi, rax
    call push_str
    pop rbx
    ret
; =====================================================================
;  ЧАСТЬ 5: вывод, форматирование чисел, математика, ошибки, строки
;  ВАЖНО: exp_d / tanh_d / urand портят ТОЛЬКО xmm0-xmm3, rax, r10 —
;  циклы в других частях хранят состояние в rdx/rcx/r8/r9.
; =====================================================================
section .rodata
nrw_magic: db "NRW1"
sh_path:   db "/bin/sh",0
sh_c:      db "-c",0
s_ni:    db "ni: "
s_ni_len equ $-s_ni
s_line:  db "строка "
s_line_len equ $-s_line
s_colon: db ": "
s_colon_len equ $-s_colon

align 8
c_0p5bits: dq 0x3FE0000000000000   ; биты double 0.5 (для or rax,[mem] —
                                   ; у or нет формы imm64, imm32 обрезается)

section .text

; =====================================================================
;  Печать
; =====================================================================

; print_str(rdi = ptr, rsi = len)
print_str:
    mov rdx, rsi
    mov rsi, rdi
    mov edi, 1                 ; stdout
    mov rax, SYS_WRITE
    syscall
    ret

print_space:
    mov byte [outbuf], ' '
    mov rdi, outbuf
    mov esi, 1
    jmp print_str_short
print_nl:
    mov byte [outbuf], 10
    mov rdi, outbuf
    mov esi, 1
print_str_short:
    mov rdx, rsi
    mov rsi, rdi
    mov edi, 1
    mov rax, SYS_WRITE
    syscall
    ret

; =====================================================================
;  dec_put(rdi = буфер, rax = значение >= 0, rsi = ширина) -> rax = длина
;  Печатает десятичное число с ведущими нулями до ширины (0 = без).
; =====================================================================
dec_put:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi               ; буфер
    mov r12, rax               ; значение
    mov r13, rsi               ; ширина
    ; цифры в dec_digits, младшие первыми (отдельно от выходного буфера)
    lea rdi, [dec_digits]
    xor ecx, ecx
.d:
    test r12, r12
    jz .dz
    mov rax, r12
    xor edx, edx
    mov r8, 10
    div r8                     ; rax = частное, rdx = остаток
    mov r12, rax               ; частное становится новым значением
    add dl, '0'
    mov [rdi], dl
    inc rdi
    inc rcx
    jmp .d
.dz:
    test rcx, rcx
    jnz .pad
    mov byte [dec_digits], '0'
    mov rcx, 1
.pad:
    mov r14, rcx               ; итоговая длина = max(цифры, ширина)
    cmp r14, r13
    jge .emit
    mov r14, r13
.emit:
    mov r8, r14
    sub r8, rcx                ; сколько ведущих нулей
    xor r9d, r9d
.zl:
    test r8, r8
    jz .digits
    mov byte [rbx + r9], '0'
    inc r9
    dec r8
    jmp .zl
.digits:
    mov r10, rcx
.dl:
    test r10, r10
    jz .fin
    dec r10
    mov al, [dec_digits + r10]
    mov [rbx + r9], al
    inc r9
    jmp .dl
.fin:
    mov rax, r14
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  print_int64(rax = знаковое целое)
; =====================================================================
print_int64:
    push rbx
    push r12
    mov rbx, rax
    test rbx, rbx
    jns .pos
    mov byte [outbuf], '-'
    mov rdi, outbuf
    mov esi, 1
    call print_str
    neg rbx
.pos:
    mov rdi, outbuf
    mov rax, rbx
    xor esi, esi
    call dec_put               ; rax = длина
    mov rdi, outbuf
    mov rsi, rax
    call print_str
    pop r12
    pop rbx
    ret

; =====================================================================
;  fmt_double(rdi = буфер, esi = prec, xmm0 = x) -> rax = длина
;  Формат: [-]целое[.дробное], prec знаков после точки.
; =====================================================================
fmt_double:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi               ; буфер
    mov r12d, esi              ; prec
    movq r13, xmm0             ; биты x
    ; спец-значения: inf / nan
    mov rax, r13
    shr rax, 52
    and rax, 0x7FF
    cmp rax, 0x7FF
    jne .normal
    mov rax, r13
    mov rdx, 0x000FFFFFFFFFFFFF
    and rax, rdx
    test rax, rax
    jnz .nan
    test r13, r13
    js .ninf
    mov dword [rbx], 'inf '
    mov eax, 3
    jmp .fin
.nan:
    mov dword [rbx], 'nan '
    mov eax, 3
    jmp .fin
.ninf:
    mov dword [rbx], '-inf'
    mov eax, 4
    jmp .fin
.normal:
    xor r13d, r13d             ; r13 = длина результата
    ; знак
    mov rax, 0x8000000000000000
    movq rdx, xmm0
    test rax, rdx
    jz .pos
    mov byte [rbx], '-'
    inc r13
    movq rdx, xmm0
    xor rdx, rax               ; |x|
    movq xmm0, rdx
.pos:
    cvttsd2si r14, xmm0        ; целая часть
    cvtsi2sd xmm1, r14
    subsd xmm0, xmm1           ; дробная часть ∈ [0,1)
    ; 10^prec: в xmm2 (double) и r9 (целое)
    movsd xmm2, [c_1]
    mov r9, 1
    mov r8, r12
.pow:
    test r8, r8
    jz .powdone
    mulsd xmm2, [c_10]
    imul r9, r9, 10
    dec r8
    jmp .pow
.powdone:
    mulsd xmm0, xmm2
    addsd xmm0, [c_h]
    cvttsd2si rax, xmm0        ; s = округлённые цифры дробной части
    cmp rax, r9
    jb .carry_ok
    inc r14                    ; перенос разряда
    sub rax, r9
.carry_ok:
    ; целая часть
    push rax
    mov rdi, rbx
    add rdi, r13
    mov rax, r14
    xor esi, esi
    call dec_put
    add r13, rax
    pop rax
    test r12, r12
    jz .frac_done
    ; точка и дробная часть с ведущими нулями
    mov byte [rbx + r13], '.'
    inc r13
    mov rdi, rbx
    add rdi, r13
    mov rsi, r12
    call dec_put
    add r13, rax
.frac_done:
    mov rax, r13
.fin:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  print_double(xmm0 = число, edi = prec)
;  Целые печатает без дробной части.
; =====================================================================
print_double:
    push rbx
    mov rbx, rdi               ; prec
    ; спец-значения — сразу в форматтер
    movq rax, xmm0
    shr rax, 52
    and rax, 0x7FF
    cmp rax, 0x7FF
    je .fmt
    cmp rax, 1070              ; |x| < 2^47 — безопасно для целого пути
    ja .fmt
    ; целое значение?
    cvttsd2si rax, xmm0
    cvtsi2sd xmm1, rax
    ucomisd xmm0, xmm1
    jne .fmt
    call print_int64
    jmp .done
.fmt:
    mov rdi, outbuf
    mov rsi, rbx
    call fmt_double            ; rax = длина
    mov rdi, outbuf
    mov rsi, rax
    call print_str
.done:
    pop rbx
    ret

; =====================================================================
;  print_matrix(rdi = матрица) — "[RxC]" и строки по 4 знака
; =====================================================================
print_matrix:
    push rbx
    push r12
    push r13
    push r14
    push r15
    mov rbx, rdi
    ; заголовок: [rows x cols]
    mov r12, 0
    mov byte [outbuf], '['
    inc r12
    mov rdi, outbuf
    add rdi, r12
    mov rax, [rbx]
    xor esi, esi
    call dec_put
    add r12, rax
    mov byte [outbuf + r12], 'x'
    inc r12
    mov rdi, outbuf
    add rdi, r12
    mov rax, [rbx+8]
    xor esi, esi
    call dec_put
    add r12, rax
    mov byte [outbuf + r12], ']'
    mov byte [outbuf + r12 + 1], 10
    add r12, 2
    mov rdi, outbuf
    mov rsi, r12
    call print_str
    ; тело матрицы
    xor r13d, r13d             ; i
.li:
    cmp r13, [rbx]
    jge .done
    xor r14d, r14d             ; j
.lj:
    cmp r14, [rbx+8]
    jge .lend
    call print_space
    mov rax, r13
    imul rax, [rbx+8]
    add rax, r14
    movsd xmm0, [rbx + rax*8 + 16]
    mov edi, 4                 ; 4 знака после точки
    call print_double
    inc r14
    jmp .lj
.lend:
    call print_nl
    inc r13
    jmp .li
.done:
    pop r15
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; =====================================================================
;  Ошибки: die_plain / die_lin — печать и выход с кодом 1
; =====================================================================
die_plain:
    push rbx
    push r12
    mov rbx, rdi               ; сообщение ptr
    mov r12, rsi               ; сообщение len
    mov rdi, s_ni
    mov rsi, s_ni_len
    call print_str
    mov rdi, rbx
    mov rsi, r12
    call print_str
    call print_nl
    mov rax, SYS_EXIT
    mov edi, 1
    syscall

die_lin:
    push rbx
    push r12
    mov rbx, rdi               ; сообщение ptr
    mov r12, rsi               ; сообщение len
    mov rdi, s_ni
    mov rsi, s_ni_len
    call print_str
    mov rdi, s_line
    mov rsi, s_line_len
    call print_str
    mov rax, [curline]
    inc rax
    call print_int64
    mov rdi, s_colon
    mov rsi, s_colon_len
    call print_str
    mov rdi, rbx
    mov rsi, r12
    call print_str
    call print_nl
    mov rax, SYS_EXIT
    mov edi, 1
    syscall

; =====================================================================
;  detect_cpu: has_avx2 = 1, если CPU+OS умеют AVX2 и FMA
; =====================================================================
detect_cpu:
    push rbx
    mov byte [has_avx2], 0
    mov eax, 1
    cpuid
    mov eax, ecx
    and eax, (1 << 27) | (1 << 28) | (1 << 12)
    cmp eax, (1 << 27) | (1 << 28) | (1 << 12)
    jne .no
    xor ecx, ecx
    xgetbv
    and eax, 6
    cmp eax, 6
    jne .no
    mov eax, 7
    xor ecx, ecx
    cpuid
    bt ebx, 5
    jnc .no
    mov byte [has_avx2], 1
.no:
    pop rbx
    ret

; =====================================================================
;  ГПСЧ: xorshift64* (зерно — счётчик тактов)
; =====================================================================
rand_next:                     ; -> rax
    mov rax, [rndstate]
    mov rdx, rax
    shr rdx, 12
    xor rax, rdx
    mov rdx, rax
    shl rdx, 25
    xor rax, rdx
    mov rdx, rax
    shr rdx, 27
    xor rax, rdx
    mov rdx, 2685821657736338717
    imul rax, rdx
    mov [rndstate], rax
    ret

urand:                         ; -> xmm0 = [0,1)
    call rand_next
    shr rax, 11                ; [0, 2^53)
    cvtsi2sd xmm0, rax
    mulsd xmm0, [c_2p53inv]
    ret

; =====================================================================
;  exp_d(xmm0) -> xmm0 = e^x
;  Разложение: e^x = 2^n * e^u, n = round(x*log2e), u = (t-n)*ln2
; =====================================================================
exp_d:
    mulsd xmm0, [c_log2e]     ; t = x*log2(e)
    ; n = trunc(t + copysign(0.5, t))
    movq rax, xmm0
    mov rdx, 0x8000000000000000
    and rax, rdx               ; знак t
    or rax, [c_0p5bits]        ; 0.5 с этим знаком (or с qword из памяти)
    movq xmm1, rax
    addsd xmm1, xmm0           ; t ± 0.5
    cvttsd2si r10, xmm1        ; n
    cvtsi2sd xmm2, r10
    subsd xmm0, xmm2           ; r = t - n ∈ [-0.5, 0.5]
    mulsd xmm0, [c_ln2]        ; u = r*ln2 ∈ [-0.347, 0.347]
    ; полином e^u по Хорнеру (коэффициенты 1/8! .. 1/2!, 1, 1)
    movsd xmm3, xmm0           ; u
    movsd xmm2, [pc7]
    mulsd xmm2, xmm3
    addsd xmm2, [pc6]
    mulsd xmm2, xmm3
    addsd xmm2, [pc5]
    mulsd xmm2, xmm3
    addsd xmm2, [pc4]
    mulsd xmm2, xmm3
    addsd xmm2, [pc3]
    mulsd xmm2, xmm3
    addsd xmm2, [pc2]
    mulsd xmm2, xmm3
    addsd xmm2, [pc1]
    mulsd xmm2, xmm3
    addsd xmm2, [c_1]
    mulsd xmm2, xmm3
    addsd xmm2, [c_1]
    ; масштаб 2^n через биты экспоненты
    mov rax, r10
    add rax, 1023
    cmp rax, 0
    jle .zero
    cmp rax, 2046
    jge .inf
    shl rax, 52
    movq xmm1, rax             ; 2^n
    mulsd xmm2, xmm1
    movsd xmm0, xmm2
    ret
.zero:
    xorps xmm0, xmm0
    ret
.inf:
    mov rax, 0x7FF0000000000000
    movq xmm0, rax
    ret

; =====================================================================
;  tanh_d(xmm0) -> xmm0 = tanh(x); кламп ±20, иначе (e^2x-1)/(e^2x+1)
; =====================================================================
tanh_d:
    ucomisd xmm0, [c_20]
    jae .one
    ucomisd xmm0, [c_m20]
    jbe .mone
    addsd xmm0, xmm0           ; 2x
    call exp_d                 ; e2
    movsd xmm1, xmm0
    subsd xmm0, [c_1]          ; e2 - 1
    addsd xmm1, [c_1]          ; e2 + 1
    divsd xmm0, xmm1
    ret
.one:
    movsd xmm0, [c_1]
    ret
.mone:
    mov rax, 0xBFF0000000000000
    movq xmm0, rax
    ret

; =====================================================================
;  strlen_c(rdi = ASCIIZ) -> rax = длина
; =====================================================================
strlen_c:
    xor eax, eax
.l:
    cmp byte [rdi + rax], 0
    je .fin
    inc rax
    jmp .l
.fin:
    ret

; =====================================================================
;  find_sub(rdi = стог, rsi = длина стога, rdx = игла, rcx = длина иглы)
;  -> rax = 1/0 (подстрока найдена?)
; =====================================================================
find_sub:
    test rcx, rcx
    jz .yes
    xor r8, r8                ; позиция в стоге
.l:
    mov rax, rsi
    sub rax, rcx              ; haylen - needlelen
    cmp r8, rax
    jg .no
    xor r9, r9
    mov r11, rdi
    add r11, r8
.b:
    cmp r9, rcx
    jge .yes
    movzx r10d, byte [r11 + r9]
    movzx eax, byte [rdx + r9]
    cmp r10d, eax
    jne .next
    inc r9
    jmp .b
.next:
    inc r8
    jmp .l
.yes:
    mov eax, 1
    ret
.no:
    xor eax, eax
    ret
