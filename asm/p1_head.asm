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
