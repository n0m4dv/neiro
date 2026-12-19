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
