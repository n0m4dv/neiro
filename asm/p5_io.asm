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
