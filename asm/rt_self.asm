; =====================================================================
;  rt_self.asm — автономный рантайм для программ, скомпилированных neiro.
;  Соглашение: значение = 64 бита; число = биты double, матрица/строка =
;  указатель. Аргументы — в rdi,rsi,rdx,rcx,r8,r9 (сырые 64 бита),
;  результат — в rax (сырые 64 бита).
;  Матрица: {rows:u64, cols:u64, data[rows*cols]:f64} (mmap, обнулена).
;  Строка:  {len:u64, bytes..., 0}.
; =====================================================================

section .rodata
rt_c1:   dq 1.0
rt_c10:  dq 10.0
rt_ch:   dq 0.5
rt_c1e9: dq 1000000000.0
rt_sh:   db "/bin/sh",0
rt_shc:  db "-c",0

; --- NEIRO-азбука (NAZ): те же таблицы, что в интерпретаторе ---
rt_naz_alpha: db "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_"
rt_naz_alpha_len equ $-rt_naz_alpha
rt_abc_ru: db "абвгдеёжзийклмнопрстуфхцчшщъыьэюяАБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ"
rt_abc_ru_len equ $-rt_abc_ru
rt_abc_en: db "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
rt_abc_en_len equ $-rt_abc_en
rt_ru_lo: db 0xD0,0xB0, 0xD0,0xB1, 0xD0,0xB2, 0xD0,0xB3, 0xD0,0xB4, 0xD0,0xB5
          db 0xD1,0x91, 0xD0,0xB6, 0xD0,0xB7, 0xD0,0xB8, 0xD0,0xB9, 0xD0,0xBA
          db 0xD0,0xBB, 0xD0,0xBC, 0xD0,0xBD, 0xD0,0xBE, 0xD0,0xBF, 0xD1,0x80
          db 0xD1,0x81, 0xD1,0x82, 0xD1,0x83, 0xD1,0x84, 0xD1,0x85, 0xD1,0x86
          db 0xD1,0x87, 0xD1,0x88, 0xD1,0x89, 0xD1,0x8A, 0xD1,0x8B, 0xD1,0x8C
          db 0xD1,0x8D, 0xD1,0x8E, 0xD1,0x8F
rt_ru_up: db 0xD0,0x90, 0xD0,0x91, 0xD0,0x92, 0xD0,0x93, 0xD0,0x94, 0xD0,0x95
          db 0xD0,0x81, 0xD0,0x96, 0xD0,0x97, 0xD0,0x98, 0xD0,0x99, 0xD0,0x9A
          db 0xD0,0x9B, 0xD0,0x9C, 0xD0,0x9D, 0xD0,0x9E, 0xD0,0x9F, 0xD0,0xA0
          db 0xD0,0xA1, 0xD0,0xA2, 0xD0,0xA3, 0xD0,0xA4, 0xD0,0xA5, 0xD0,0xA6
          db 0xD0,0xA7, 0xD0,0xA8, 0xD0,0xA9, 0xD0,0xAA, 0xD0,0xAB, 0xD0,0xAC
          db 0xD0,0xAD, 0xD0,0xAE, 0xD0,0xAF

section .bss
rt_iobuf:  resb 1048576
rt_numbuf: resb 64
rt_tmpdec: resb 32
rt_statbuf: resb 144
rt_wait:   resq 1
rt_argv:   resq 4
rt_chbuf:  resb 8
rt_ts:     resq 2
rt_saved_sp: resq 1
rt_argv_base: resq 1
rt_argc_v: resq 1
rt_envp:   resq 1
rt_strarena: resb 4194304

section .data
rt_strup: dq rt_strarena

section .text

; ---------------------------------------------------------------------
;  rt_mkmat(rdi=rows:int, rsi=cols:int) -> rax = матрица
; ---------------------------------------------------------------------
rt_mkmat:
    push rbx
    push r12
    mov r12, rdi
    mov rbx, rsi
    mov rax, r12
    imul rax, rbx
    shl rax, 3
    add rax, 16
    mov rsi, rax
    xor edi, edi
    mov rdx, 3
    mov r10, 0x22
    mov r8, -1
    xor r9d, r9d
    mov rax, 9
    syscall
    mov [rax], r12
    mov [rax+8], rbx
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------
;  rt_zeros(rows, cols) -> матрица
; ---------------------------------------------------------------------
rt_zeros:
    movq xmm0, rdi
    cvttsd2si rdi, xmm0
    movq xmm0, rsi
    cvttsd2si rsi, xmm0
    jmp rt_mkmat

; ---------------------------------------------------------------------
;  rt_ones(rows, cols) -> матрица из единиц
; ---------------------------------------------------------------------
rt_ones:
    movq xmm0, rdi
    cvttsd2si rdi, xmm0
    movq xmm0, rsi
    cvttsd2si rsi, xmm0
    call rt_mkmat
    mov rcx, [rax]
    imul rcx, [rax+8]
    lea rdx, [rax+16]
    mov r8, 0x3FF0000000000000
.fill:
    test rcx, rcx
    jz .done
    mov [rdx], r8
    add rdx, 8
    dec rcx
    jmp .fill
.done:
    ret

; ---------------------------------------------------------------------
;  rt_at(m, i, j) -> биты элемента
; ---------------------------------------------------------------------
rt_at:
    movq xmm0, rsi
    cvttsd2si rsi, xmm0
    movq xmm0, rdx
    cvttsd2si rdx, xmm0
    mov rax, rsi
    imul rax, [rdi+8]
    add rax, rdx
    mov rax, [rdi+rax*8+16]
    ret

; ---------------------------------------------------------------------
;  rt_setat(m, i, j, v) -> 1.0
; ---------------------------------------------------------------------
rt_setat:
    movq xmm0, rsi
    cvttsd2si rsi, xmm0
    movq xmm0, rdx
    cvttsd2si rdx, xmm0
    mov rax, rsi
    imul rax, [rdi+8]
    add rax, rdx
    mov [rdi+rax*8+16], rcx
    mov rax, rdi
    ret

; ---------------------------------------------------------------------
;  rt_rows(m), rt_cols(m) -> число
; ---------------------------------------------------------------------
rt_rows:
    mov rax, [rdi]
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    ret
rt_cols:
    mov rax, [rdi+8]
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    ret

; ---------------------------------------------------------------------
;  rt_readfile(path) -> матрица байтов n×1
; ---------------------------------------------------------------------
rt_readfile:
    push rbx
    push r12
    push r13
    push r14
    lea rdi, [rdi+8]
    xor esi, esi
    xor edx, edx
    mov rax, 2
    syscall
    test rax, rax
    js .fail
    mov r13, rax
    mov rdi, r13
    lea rsi, [rt_statbuf]
    mov rax, 5
    syscall
    test rax, rax
    js .closefail
    mov rbx, [rt_statbuf+48]
    test rbx, rbx
    jns .szok
    xor ebx, ebx
.szok:
    cmp rbx, 1048576
    jbe .cap
    mov rbx, 1048576
.cap:
    mov rdi, r13
    lea rsi, [rt_iobuf]
    mov rdx, rbx
    xor eax, eax
    syscall
    test rax, rax
    jns .rd
    xor eax, eax
.rd:
    mov r14, rax
    mov rdi, r13
    mov rax, 3
    syscall
    mov rdi, r14
    mov esi, 1
    call rt_mkmat
    mov r12, rax
    xor rcx, rcx
.expand:
    cmp rcx, r14
    jge .done
    movzx eax, byte [rt_iobuf+rcx]
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    mov [r12+rcx*8+16], rax
    inc rcx
    jmp .expand
.done:
    mov rax, r12
    pop r14
    pop r13
    pop r12
    pop rbx
    ret
.closefail:
    mov rdi, r13
    mov rax, 3
    syscall
.fail:
    xor edi, edi
    mov esi, 1
    call rt_mkmat
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------
;  rt_fopen(path) -> fd (биты числа; -1 при ошибке)
; ---------------------------------------------------------------------
rt_fopen:
    lea rdi, [rdi+8]
    mov esi, 0x241
    mov edx, 420
    mov rax, 2
    syscall
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    ret

; ---------------------------------------------------------------------
;  rt_fputs(fd, str) -> 1.0
; ---------------------------------------------------------------------
rt_fputs:
    push rbx
    mov rbx, rsi
    movq xmm0, rdi
    cvttsd2si rdi, xmm0
    lea rsi, [rbx+8]
    mov rdx, [rbx]
    mov rax, 1
    syscall
    mov rax, 0x3FF0000000000000
    pop rbx
    ret

; ---------------------------------------------------------------------
;  rt_fputc(fd, code) -> 1.0
; ---------------------------------------------------------------------
rt_fputc:
    movq xmm0, rsi
    cvttsd2si rax, xmm0
    mov [rt_chbuf], al
    movq xmm0, rdi
    cvttsd2si rdi, xmm0
    lea rsi, [rt_chbuf]
    mov edx, 1
    mov rax, 1
    syscall
    mov rax, 0x3FF0000000000000
    ret

; ---------------------------------------------------------------------
;  rt_putu(rdi=buf, rax=value>=0, rsi=width) -> rax=len
; ---------------------------------------------------------------------
rt_putu:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov r12, rax
    mov r13, rsi
    lea rdi, [rt_tmpdec]
    xor ecx, ecx
.d:
    test r12, r12
    jz .dz
    mov rax, r12
    xor edx, edx
    mov r8, 10
    div r8
    mov r12, rax
    add dl, '0'
    mov [rdi], dl
    inc rdi
    inc rcx
    jmp .d
.dz:
    test rcx, rcx
    jnz .pad
    mov byte [rt_tmpdec], '0'
    mov rcx, 1
.pad:
    mov r14, rcx
    cmp r14, r13
    jge .emit
    mov r14, r13
.emit:
    mov r8, r14
    sub r8, rcx
    xor r9d, r9d
.zl:
    test r8, r8
    jz .digits
    mov byte [rbx+r9], '0'
    inc r9
    dec r8
    jmp .zl
.digits:
    mov r10, rcx
.dl:
    test r10, r10
    jz .fin
    dec r10
    mov al, [rt_tmpdec+r10]
    mov [rbx+r9], al
    inc r9
    jmp .dl
.fin:
    mov rax, r14
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------
;  rt_fputi(fd, n) -> 1.0
; ---------------------------------------------------------------------
rt_fputi:
    push rbx
    push r12
    movq xmm0, rsi
    cvttsd2si rbx, xmm0
    movq xmm0, rdi
    cvttsd2si r12, xmm0
    test rbx, rbx
    jns .pos
    mov byte [rt_chbuf], '-'
    mov rdi, r12
    lea rsi, [rt_chbuf]
    mov edx, 1
    mov rax, 1
    syscall
    neg rbx
.pos:
    lea rdi, [rt_numbuf]
    mov rax, rbx
    xor esi, esi
    call rt_putu
    mov edx, eax
    mov rdi, r12
    lea rsi, [rt_numbuf]
    mov rax, 1
    syscall
    mov rax, 0x3FF0000000000000
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------
;  rt_fmt(rdi=buf, esi=prec, xmm0=x) -> rax=len
; ---------------------------------------------------------------------
rt_fmt:
    push rbx
    push r12
    push r13
    push r14
    mov rbx, rdi
    mov r12d, esi
    xor r13d, r13d
    movq rax, xmm0
    test rax, rax
    jns .pos
    mov byte [rbx], '-'
    inc r13
    mov rax, 0x8000000000000000
    movq rdx, xmm0
    xor rdx, rax
    movq xmm0, rdx
.pos:
    cvttsd2si r14, xmm0
    cvtsi2sd xmm1, r14
    subsd xmm0, xmm1
    movsd xmm2, [rt_c1]
    mov r9, 1
    mov r8, r12
.pow:
    test r8, r8
    jz .powdone
    mulsd xmm2, [rt_c10]
    imul r9, r9, 10
    dec r8
    jmp .pow
.powdone:
    mulsd xmm0, xmm2
    addsd xmm0, [rt_ch]
    cvttsd2si rax, xmm0
    cmp rax, r9
    jb .ok
    inc r14
    sub rax, r9
.ok:
    push rax
    lea rdi, [rbx+r13]
    mov rax, r14
    xor esi, esi
    call rt_putu
    add r13, rax
    pop rax
    test r12, r12
    jz .done
    mov byte [rbx+r13], '.'
    inc r13
    lea rdi, [rbx+r13]
    mov rsi, r12
    call rt_putu
    add r13, rax
.done:
    mov rax, r13
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------
;  rt_fputf(fd, x) -> 1.0
; ---------------------------------------------------------------------
rt_fputf:
    push rbx
    movq xmm0, rdi
    cvttsd2si rbx, xmm0
    movq xmm0, rsi
    lea rdi, [rt_numbuf]
    mov esi, 6
    call rt_fmt
    mov edx, eax
    mov rdi, rbx
    lea rsi, [rt_numbuf]
    mov rax, 1
    syscall
    mov rax, 0x3FF0000000000000
    pop rbx
    ret

; ---------------------------------------------------------------------
;  rt_fclose(fd) -> 1.0
; ---------------------------------------------------------------------
rt_fclose:
    movq xmm0, rdi
    cvttsd2si rdi, xmm0
    mov rax, 3
    syscall
    mov rax, 0x3FF0000000000000
    ret

; ---------------------------------------------------------------------
;  rt_exec(cmd) -> код выхода (число)
; ---------------------------------------------------------------------
rt_exec:
    push rbx
    push r12
    mov r12, rdi
    lea rax, [rt_sh]
    mov [rt_argv], rax
    lea rax, [rt_shc]
    mov [rt_argv+8], rax
    lea rax, [r12+8]
    mov [rt_argv+16], rax
    mov qword [rt_argv+24], 0
    mov rax, 57
    syscall
    test rax, rax
    js .fail
    jz .child
    mov rdi, rax
    lea rsi, [rt_wait]
    xor edx, edx
    xor r10d, r10d
    mov rax, 61
    syscall
    mov rax, [rt_wait]
    shr rax, 8
    and rax, 0xff
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    pop r12
    pop rbx
    ret
.child:
    lea rdi, [rt_sh]
    lea rsi, [rt_argv]
    mov rdx, [rel rt_envp]
    mov rax, 59
    syscall
    mov rax, 60
    mov edi, 127
    syscall
.fail:
    mov rax, 0x3FF0000000000000
    pop r12
    pop rbx
    ret

; ---------------------------------------------------------------------
;  rt_time() -> секунды с эпохи (double)
; ---------------------------------------------------------------------
rt_time:
    xor edi, edi
    lea rsi, [rt_ts]
    mov rax, 228
    syscall
    cvtsi2sd xmm0, qword [rt_ts]
    cvtsi2sd xmm1, qword [rt_ts+8]
    divsd xmm1, [rt_c1e9]
    addsd xmm0, xmm1
    movq rax, xmm0
    ret

; ---------------------------------------------------------------------
;  rt_mod(a, b) -> a % b (целочисленный остаток как double)
; ---------------------------------------------------------------------
rt_mod:
    movq xmm0, rdi
    cvttsd2si rdi, xmm0
    movq xmm0, rsi
    cvttsd2si rsi, xmm0
    mov rax, rdi
    cqo
    idiv rsi
    cvtsi2sd xmm0, rdx
    movq rax, xmm0
    ret

; ---------------------------------------------------------------------
;  Печать: rt_print_num(x), rt_print_str(s), rt_print_space, rt_print_nl
; ---------------------------------------------------------------------
rt_print_num:
    movq xmm0, rdi
    mov rax, rdi
    shr rax, 52
    and eax, 0x7FF
    cmp eax, 0x7FF
    je .fmt
    cmp eax, 1070
    ja .fmt
    cvttsd2si rax, xmm0
    cvtsi2sd xmm1, rax
    ucomisd xmm0, xmm1
    jne .fmt
    test rax, rax
    jns .ipos
    mov byte [rt_numbuf], '-'
    neg rax
    lea rdi, [rt_numbuf+1]
    xor esi, esi
    call rt_putu
    inc eax
    mov edx, eax
    lea rsi, [rt_numbuf]
    mov edi, 1
    mov rax, 1
    syscall
    ret
.ipos:
    lea rdi, [rt_numbuf]
    xor esi, esi
    call rt_putu
    mov edx, eax
    lea rsi, [rt_numbuf]
    mov edi, 1
    mov rax, 1
    syscall
    ret
.fmt:
    movq xmm0, rdi
    lea rdi, [rt_numbuf]
    mov esi, 6
    call rt_fmt
    mov edx, eax
    lea rsi, [rt_numbuf]
    mov edi, 1
    mov rax, 1
    syscall
    ret

rt_print_str:
    mov rdx, [rdi]
    lea rsi, [rdi+8]
    mov edi, 1
    mov rax, 1
    syscall
    ret

rt_print_space:
    mov byte [rt_chbuf], ' '
    mov edi, 1
    lea rsi, [rt_chbuf]
    mov edx, 1
    mov rax, 1
    syscall
    ret

rt_print_nl:
    mov byte [rt_chbuf], 10
    mov edi, 1
    lea rsi, [rt_chbuf]
    mov edx, 1
    mov rax, 1
    syscall
    ret

; ---------------------------------------------------------------------
;  rt_strlen(rdi) -> rax = длина C-строки
; ---------------------------------------------------------------------
rt_strlen:
    xor rax, rax
.l:
    cmp byte [rdi+rax], 0
    je .d
    inc rax
    jmp .l
.d:
    ret

; ---------------------------------------------------------------------
;  rt_arg(n) -> строка (n-й аргумент после имени бинарника)
; ---------------------------------------------------------------------
rt_arg:
    push rbx
    push r12
    push r13
    movq xmm0, rdi
    cvttsd2si r12, xmm0
    inc r12                     ; skip binary name
    mov rbx, [rt_argc_v]
    cmp r12, rbx
    jge .empty
    mov rbx, [rt_argv_base]
    mov r13, [rbx+r12*8]
    test r13, r13
    jz .empty
    mov rdi, r13
    call rt_strlen
    mov rbx, [rt_strup]
    mov [rbx], rax
    lea r8, [rbx+8]
    mov rcx, rax
    mov rsi, r13
    mov rdi, r8
.cp:
    test rcx, rcx
    jz .cpd
    mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    dec rcx
    jmp .cp
.cpd:
    mov byte [rdi], 0
    inc rdi
    mov [rt_strup], rdi
    mov rax, rbx
    pop r13
    pop r12
    pop rbx
    ret
.empty:
    lea rax, [rt_empty]
    pop r13
    pop r12
    pop rbx
    ret

rt_argc:
    mov rax, [rt_argc_v]
    sub rax, 1
    jns .ok
    xor eax, eax
.ok:
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    ret

rt_version:
    lea rax, [rt_ver_str]
    ret

rt_lang:
    lea rax, [rt_lang_str]
    ret

rt_exit:
    movq xmm0, rdi
    cvttsd2si rdi, xmm0
    mov rax, 60
    syscall
    ret

; ---------------------------------------------------------------------
;  UTF-8: rt_slen считает кодовые точки, rt_schr возвращает кодовую точку.
;  rt_blen/rt_bchr — низкоуровневый доступ к байтам (для self/nc.nr).
; ---------------------------------------------------------------------
rt_utf8_len:                     ; rdi = строка -> rax = символов
    mov rsi, [rdi]               ; байтовая длина
    lea rdx, [rdi+8]
    xor eax, eax
    xor ecx, ecx
.loop:
    cmp rcx, rsi
    jge .done
    movzx r8d, byte [rdx+rcx]
    and r8d, 0xC0
    cmp r8d, 0x80
    je .next
    inc rax
.next:
    inc rcx
    jmp .loop
.done:
    ret

rt_utf8_char_off:                ; rdi=строка, rsi=индекс символа -> rax=offset
    mov r9, [rdi]
    lea rdx, [rdi+8]
    xor eax, eax
    xor ecx, ecx
.loop:
    cmp rcx, rsi
    jge .done
    cmp rax, r9
    jge .done
.skip:
    inc rax
    cmp rax, r9
    jge .skipped
    movzx r8d, byte [rdx+rax]
    and r8d, 0xC0
    cmp r8d, 0x80
    je .skip
.skipped:
    inc rcx
    jmp .loop
.done:
    ret

rt_utf8_decode:                  ; rdi = начало символа -> rax = кодовая точка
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
    movzx eax, byte [rdi]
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

rt_blen:                         ; rdi=строка -> rax=байт (double)
    mov rax, [rdi]
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    ret

rt_bchr:                         ; rdi=строка, rsi=байтовый индекс
    movq xmm0, rsi
    cvttsd2si rsi, xmm0
    xor eax, eax
    test rsi, rsi
    js .push
    cmp rsi, [rdi]
    jge .push
    movzx eax, byte [rdi+rsi+8]
.push:
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    ret

rt_streq:                        ; rdi=a, rsi=b -> rax=1.0/0.0
    mov rcx, [rdi]
    cmp rcx, [rsi]
    jne .no
    lea rdx, [rdi+8]
    lea r8, [rsi+8]
    xor eax, eax
.loop:
    cmp rax, rcx
    jge .yes
    mov r9b, [rdx+rax]
    cmp r9b, [r8+rax]
    jne .no
    inc rax
    jmp .loop
.yes:
    mov rax, 0x3ff0000000000000
    ret
.no:
    xor eax, eax
    ret

; --- scalar math (0.6.x parity, где применимо) ---
rt_abs:
    movq xmm0, rdi
    mov rax, 0x7fffffffffffffff
    movq xmm1, rax
    andpd xmm0, xmm1
    movq rax, xmm0
    ret
rt_sqrt:
    movq xmm0, rdi
    sqrtsd xmm0, xmm0
    movq rax, xmm0
    ret
rt_floor:
    movq xmm0, rdi
    roundsd xmm0, xmm0, 0x09
    movq rax, xmm0
    ret
rt_ceil:
    movq xmm0, rdi
    roundsd xmm0, xmm0, 0x0A
    movq rax, xmm0
    ret
rt_round:
    movq xmm0, rdi
    roundsd xmm0, xmm0, 0x00
    movq rax, xmm0
    ret
rt_min:
    movq xmm0, rdi
    movq xmm1, rsi
    minsd xmm0, xmm1
    movq rax, xmm0
    ret
rt_max:
    movq xmm0, rdi
    movq xmm1, rsi
    maxsd xmm0, xmm1
    movq rax, xmm0
    ret
rt_pow:                          ; a^b (integer b, b>=0)
    movq xmm0, rdi
    movq xmm1, rsi
    cvttsd2si rcx, xmm1
    mov rax, 0x3ff0000000000000  ; 1.0
    movq xmm2, rax
    test rcx, rcx
    jle .done
.loop:
    mulsd xmm2, xmm0
    dec rcx
    jnz .loop
.done:
    movq rax, xmm2
    ret

; --- text/utils ---
rt_mkstr_empty:
    mov rbx, [rt_strup]
    mov qword [rbx], 0
    mov byte [rbx+8], 0
    lea rdi, [rbx+9]
    mov [rt_strup], rdi
    mov rax, rbx
    ret

rt_tostr:                        ; number -> string (6 decimals)
    movq xmm0, rdi
    lea rdi, [rt_numbuf]
    mov esi, 6
    call rt_fmt
    push rbx
    push r12
    mov r12, rax
    mov rbx, [rt_strup]
    mov [rbx], r12
    lea rdi, [rbx+8]
    lea rsi, [rt_numbuf]
    mov rcx, r12
.tcp:
    test rcx, rcx
    jz .td
    mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    dec rcx
    jmp .tcp
.td:
    mov byte [rdi], 0
    inc rdi
    mov [rt_strup], rdi
    mov rax, rbx
    pop r12
    pop rbx
    ret

rt_itos:                         ; integer -> string
    movq xmm0, rdi
    cvttsd2si rax, xmm0
    push rbx
    push r12
    lea rdi, [rt_numbuf]
    xor esi, esi
    call rt_putu
    mov r12, rax
    mov rbx, [rt_strup]
    mov [rbx], r12
    lea rdi, [rbx+8]
    lea rsi, [rt_numbuf]
    mov rcx, r12
.icp:
    test rcx, rcx
    jz .id
    mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    dec rcx
    jmp .icp
.id:
    mov byte [rdi], 0
    inc rdi
    mov [rt_strup], rdi
    mov rax, rbx
    pop r12
    pop rbx
    ret

rt_tonum:                        ; string -> number (simple int/dec)
    lea rsi, [rdi+8]
    mov rcx, [rdi]
    xor eax, eax
    xor r8d, r8d                 ; sign
    xor r9d, r9d
    cmp rcx, 0
    je .tz
    cmp byte [rsi], '-'
    jne .ti
    mov r8d, 1
    inc rsi
    dec rcx
.ti:
    cmp rcx, 0
    je .tf
    movzx edx, byte [rsi]
    cmp dl, '.'
    je .tdot
    cmp dl, '0'
    jb .tf
    cmp dl, '9'
    ja .tf
    imul rax, rax, 10
    sub dl, '0'
    movzx edx, dl
    add rax, rdx
    inc rsi
    dec rcx
    jmp .ti
.tdot:
    inc rsi
    dec rcx
    mov r10, 1
    mov r11, 0
.td2:
    cmp rcx, 0
    je .tfrac
    movzx edx, byte [rsi]
    cmp dl, '0'
    jb .tfrac
    cmp dl, '9'
    ja .tfrac
    imul r11, r11, 10
    sub dl, '0'
    movzx edx, dl
    add r11, rdx
    imul r10, r10, 10
    inc rsi
    dec rcx
    jmp .td2
.tfrac:
    cvtsi2sd xmm0, rax
    cvtsi2sd xmm1, r11
    cvtsi2sd xmm2, r10
    divsd xmm1, xmm2
    addsd xmm0, xmm1
    jmp .ts
.tf:
    cvtsi2sd xmm0, rax
    jmp .ts
.tz:
    xorpd xmm0, xmm0
.ts:
    test r8d, r8d
    jz .tdn
    mov rax, 0x8000000000000000
    movq xmm1, rax
    xorpd xmm0, xmm1
.tdn:
    movq rax, xmm0
    ret

rt_chr:                          ; code -> 1-char UTF-8 string
    push rbx
    push r12
    push r13
    movq xmm0, rdi
    cvttsd2si rbx, xmm0
    mov r12, [rt_strup]
    test rbx, rbx
    js .empty
    cmp rbx, 0x10FFFF
    ja .empty
    cmp rbx, 0xD800
    jb .enc
    cmp rbx, 0xDFFF
    jbe .empty
.enc:
    cmp rbx, 0x7F
    ja .two
    mov [r12+8], bl
    mov r13, 1
    jmp .fin
.two:
    cmp rbx, 0x7FF
    ja .three
    mov rax, rbx
    shr rax, 6
    or al, 0xC0
    mov [r12+8], al
    mov rax, rbx
    and al, 0x3F
    or al, 0x80
    mov [r12+9], al
    mov r13, 2
    jmp .fin
.three:
    cmp rbx, 0xFFFF
    ja .four
    mov rax, rbx
    shr rax, 12
    or al, 0xE0
    mov [r12+8], al
    mov rax, rbx
    shr rax, 6
    and al, 0x3F
    or al, 0x80
    mov [r12+9], al
    mov rax, rbx
    and al, 0x3F
    or al, 0x80
    mov [r12+10], al
    mov r13, 3
    jmp .fin
.four:
    mov rax, rbx
    shr rax, 18
    or al, 0xF0
    mov [r12+8], al
    mov rax, rbx
    shr rax, 12
    and al, 0x3F
    or al, 0x80
    mov [r12+9], al
    mov rax, rbx
    shr rax, 6
    and al, 0x3F
    or al, 0x80
    mov [r12+10], al
    mov rax, rbx
    and al, 0x3F
    or al, 0x80
    mov [r12+11], al
    mov r13, 4
.fin:
    mov [r12], r13
    lea rax, [r12+8]
    add rax, r13
    mov byte [rax], 0
    inc rax
    mov [rt_strup], rax
    mov rax, r12
    pop r13
    pop r12
    pop rbx
    ret
.empty:
    mov qword [r12], 0
    mov byte [r12+8], 0
    lea rax, [r12+9]
    mov [rt_strup], rax
    mov rax, r12
    pop r13
    pop r12
    pop rbx
    ret

; rt_env(name) -> string or ""
rt_env:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi               ; name str
    mov r13, [r12]
    mov r14, [rt_envp]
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
    call rt_strlen
    mov r9, rax
    mov rbx, [rt_strup]
    mov [rbx], r9
    lea rdi, [rbx+8]
    mov rax, [r14]
    lea rsi, [rax+r13+1]
    mov rcx, r9
.ecp:
    test rcx, rcx
    jz .ed
    mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    dec rcx
    jmp .ecp
.ed:
    mov byte [rdi], 0
    inc rdi
    mov [rt_strup], rdi
    mov rax, rbx
    jmp .ret
.nomatch:
    add r14, 8
    jmp .search
.empty:
    lea rax, [rt_empty]
.ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret


; --- more 0.6.x parity ---
rt_log:
    movq xmm0, rdi
    xorpd xmm1, xmm1
    comisd xmm0, xmm1
    jbe .bad
    sub rsp, 16
    movsd [rsp], xmm0
    fldln2
    fld qword [rsp]
    fyl2x
    fstp qword [rsp]
    movsd xmm0, [rsp]
    add rsp, 16
    movq rax, xmm0
    ret
.bad:
    mov rax, 0xc1cdcd6500000000
    ret

rt_relu:
    movq xmm0, rdi
    xorpd xmm1, xmm1
    maxsd xmm0, xmm1
    movq rax, xmm0
    ret

rt_argmax:
    mov rcx, [rdi]
    imul rcx, [rdi+8]
    test rcx, rcx
    jz .zero
    lea rsi, [rdi+16]
    movsd xmm0, [rsi]
    xor rax, rax
    mov rdx, 1
.loop:
    cmp rdx, rcx
    jge .done
    movsd xmm1, [rsi+rdx*8]
    comisd xmm1, xmm0
    jbe .next
    movsd xmm0, xmm1
    mov rax, rdx
.next:
    inc rdx
    jmp .loop
.done:
    cvtsi2sd xmm0, rax
    movq rax, xmm0
    ret
.zero:
    xor eax, eax
    ret

rt_read_text:
    push rbx
    push r12
    push r13
    push r14
    mov r14, rdi
    lea rdi, [r14+8]
    xor esi, esi
    xor edx, edx
    mov rax, 2
    syscall
    test rax, rax
    js .fail
    mov r13, rax
    mov rdi, r13
    lea rsi, [rt_iobuf]
    mov edx, 1048575
    xor eax, eax
    syscall
    test rax, rax
    jns .rdok
    xor eax, eax
.rdok:
    mov r12, rax
    mov rdi, r13
    mov rax, 3
    syscall
    mov rbx, [rt_strup]
    mov [rbx], r12
    lea rdi, [rbx+8]
    lea rsi, [rt_iobuf]
    mov rcx, r12
.cp:
    test rcx, rcx
    jz .cd
    mov al, [rsi]
    mov [rdi], al
    inc rsi
    inc rdi
    dec rcx
    jmp .cp
.cd:
    mov byte [rdi], 0
    inc rdi
    mov [rt_strup], rdi
    mov rax, rbx
    jmp .ret
.fail:
    lea rax, [rt_empty]
.ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

rt_write_text:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi               ; path
    mov r13, rsi               ; content
    lea rdi, [r12+8]
    mov esi, 0x241
    mov edx, 420
    mov rax, 2
    syscall
    test rax, rax
    js .fail
    mov r14, rax               ; fd
    lea rsi, [r13+8]
    mov rbx, [r13]             ; remaining
.wloop:
    test rbx, rbx
    jz .wdone
    mov rdi, r14
    mov rdx, rbx
    mov rax, 1
    syscall
    cmp rax, 0
    jle .werr
    add rsi, rax
    sub rbx, rax
    jmp .wloop
.werr:
    mov rdi, r14
    mov rax, 3
    syscall
    jmp .fail
.wdone:
    mov rdi, r14
    mov rax, 3
    syscall
    mov rax, 0x3ff0000000000000
    jmp .ret
.fail:
    mov rax, 0xbff0000000000000
.ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

rt_append_text:
    push rbx
    push r12
    push r13
    push r14
    mov r12, rdi
    mov r13, rsi
    lea rdi, [r12+8]
    mov esi, 0x441
    mov edx, 420
    mov rax, 2
    syscall
    test rax, rax
    js .fail
    mov r14, rax
    lea rsi, [r13+8]
    mov rbx, [r13]
.wloop:
    test rbx, rbx
    jz .wdone
    mov rdi, r14
    mov rdx, rbx
    mov rax, 1
    syscall
    cmp rax, 0
    jle .werr
    add rsi, rax
    sub rbx, rax
    jmp .wloop
.werr:
    mov rdi, r14
    mov rax, 3
    syscall
    jmp .fail
.wdone:
    mov rdi, r14
    mov rax, 3
    syscall
    mov rax, 0x3ff0000000000000
    jmp .ret
.fail:
    mov rax, 0xbff0000000000000
.ret:
    pop r14
    pop r13
    pop r12
    pop rbx
    ret

section .rodata
rt_empty: dq 0
rt_ver_str: db 13, "neiro 0.7.0.5", 0
rt_lang_str: db 2, "ru", 0
