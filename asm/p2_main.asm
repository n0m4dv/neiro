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
