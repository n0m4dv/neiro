# nc.nr — компилятор neiro -> x86-64 (self-hosting)
# Использование: ni self/nc.nr input.nr output
# Требует наличия asm/rt_self.asm в текущем каталоге.

func is_digit(c)
    if c >= 48
        if c <= 57
            return 1
        end
    end
    return 0
end

func is_alpha(c)
    if c == 95
        return 1
    end
    if c >= 128
        return 1
    end
    if c >= 65
        if c <= 90
            return 1
        end
    end
    if c >= 97
        if c <= 122
            return 1
        end
    end
    return 0
end

func is_space(c)
    if c == 32
        return 1
    end
    if c == 9
        return 1
    end
    if c == 13
        return 1
    end
    return 0
end

func tok_add(T, S, kind, val, start, len)
    let i = at(S, 0, 0)
    let T = setat(T, i, 0, kind)
    let T = setat(T, 200000 + i, 0, val)
    let T = setat(T, 400000 + i, 0, start)
    let T = setat(T, 600000 + i, 0, len)
    let S = setat(S, 0, 0, i + 1)
    return i
end

func lex(src, T, S)
    let n = rows(src)
    let i = 0
    while i < n
        let c = at(src, i, 0)
        if c == 35
            while i < n
                if at(src, i, 0) == 10
                    break
                end
                let i = i + 1
            end
        else
            if c == 10
                tok_add(T, S, 5, 0, i, 1)
                let i = i + 1
            else
                if is_space(c) == 1
                    let i = i + 1
                else
                    if is_digit(c) == 1
                        let j = i
                        while j < n
                            let d = at(src, j, 0)
                            if is_digit(d) == 1
                                let j = j + 1
                            else
                                if d == 46
                                    let j = j + 1
                                else
                                    if d == 101
                                        let j = j + 1
                                        if j < n
                                            let e = at(src, j, 0)
                                            if e == 43
                                                let j = j + 1
                                            else
                                                if e == 45
                                                    let j = j + 1
                                                end
                                            end
                                        end
                                    else
                                        if d == 69
                                            let j = j + 1
                                            if j < n
                                                let e = at(src, j, 0)
                                                if e == 43
                                                    let j = j + 1
                                                else
                                                    if e == 45
                                                        let j = j + 1
                                                    end
                                                end
                                            end
                                        else
                                            break
                                        end
                                    end
                                end
                            end
                        end
                        tok_add(T, S, 1, 0, i, j - i)
                        let i = j
                    else
                        if is_alpha(c) == 1
                            let j = i + 1
                            while j < n
                                if is_alpha(at(src, j, 0)) == 1
                                    let j = j + 1
                                else
                                    if is_digit(at(src, j, 0)) == 1
                                        let j = j + 1
                                    else
                                        break
                                    end
                                end
                            end
                            tok_add(T, S, 2, 0, i, j - i)
                            let i = j
                        else
                            if c == 34
                                let j = i + 1
                                while j < n
                                    if at(src, j, 0) == 34
                                        break
                                    end
                                    let j = j + 1
                                end
                                tok_add(T, S, 4, 0, i + 1, j - i - 1)
                                let i = j + 1
                            else
                                tok_add(T, S, 3, 0, i, 1)
                                let i = i + 1
                            end
                        end
                    end
                end
            end
        end
    end
    tok_add(T, S, 6, 0, n, 0)
    return 0
end

func tk_kind(T, S)
    return at(T, at(S, 12, 0), 0)
end

func adv(S)
    let S = setat(S, 12, 0, at(S, 12, 0) + 1)
    return 0
end

func cur_byte(src, T, S)
    return at(src, at(T, 400000 + at(S, 12, 0), 0), 0)
end

func is_lparen(src, T, S)
    if tk_kind(T, S) == 3
        if cur_byte(src, T, S) == 40
            return 1
        end
    end
    return 0
end

func is_rparen(src, T, S)
    if tk_kind(T, S) == 3
        if cur_byte(src, T, S) == 41
            return 1
        end
    end
    return 0
end

func is_comma(src, T, S)
    if tk_kind(T, S) == 3
        if cur_byte(src, T, S) == 44
            return 1
        end
    end
    return 0
end

func tok_eq(src, T, ti, s)
    let ln = at(T, 600000 + ti, 0)
    if ln != blen(s)
        return 0
    end
    let j = 0
    let st = at(T, 400000 + ti, 0)
    while j < ln
        if at(src, st + j, 0) != bchr(s, j)
            return 0
        end
        let j = j + 1
    end
    return 1
end

func kw2(src, T, ti, a, b)
    if tok_eq(src, T, ti, a) == 1
        return 1
    end
    if tok_eq(src, T, ti, b) == 1
        return 1
    end
    return 0
end

func is_builtin(src, T, S, ti)
    if tok_eq(src, T, ti, "zeros") == 1
        return 1
    end
    if tok_eq(src, T, ti, "ones") == 1
        return 1
    end
    if tok_eq(src, T, ti, "at") == 1
        return 1
    end
    if tok_eq(src, T, ti, "setat") == 1
        return 1
    end
    if tok_eq(src, T, ti, "rows") == 1
        return 1
    end
    if tok_eq(src, T, ti, "cols") == 1
        return 1
    end
    if tok_eq(src, T, ti, "readfile") == 1
        return 1
    end
    if tok_eq(src, T, ti, "fopen") == 1
        return 1
    end
    if tok_eq(src, T, ti, "fputs") == 1
        return 1
    end
    if tok_eq(src, T, ti, "fputc") == 1
        return 1
    end
    if tok_eq(src, T, ti, "fputi") == 1
        return 1
    end
    if tok_eq(src, T, ti, "fputf") == 1
        return 1
    end
    if tok_eq(src, T, ti, "fclose") == 1
        return 1
    end
    if tok_eq(src, T, ti, "exec") == 1
        return 1
    end
    if tok_eq(src, T, ti, "arg") == 1
        return 1
    end
    if tok_eq(src, T, ti, "slen") == 1
        return 1
    end
    if tok_eq(src, T, ti, "schr") == 1
        return 1
    end
    if tok_eq(src, T, ti, "blen") == 1
        return 1
    end
    if tok_eq(src, T, ti, "bchr") == 1
        return 1
    end
    if tok_eq(src, T, ti, "streq") == 1
        return 1
    end
    if tok_eq(src, T, ti, "time") == 1
        return 1
    end
    if tok_eq(src, T, ti, "argc") == 1
        return 1
    end
    if tok_eq(src, T, ti, "env") == 1
        return 1
    end
    if tok_eq(src, T, ti, "exit") == 1
        return 1
    end
    if tok_eq(src, T, ti, "version") == 1
        return 1
    end
    if tok_eq(src, T, ti, "lang") == 1
        return 1
    end
    if tok_eq(src, T, ti, "abs") == 1
        return 1
    end
    if tok_eq(src, T, ti, "sqrt") == 1
        return 1
    end
    if tok_eq(src, T, ti, "floor") == 1
        return 1
    end
    if tok_eq(src, T, ti, "ceil") == 1
        return 1
    end
    if tok_eq(src, T, ti, "round") == 1
        return 1
    end
    if tok_eq(src, T, ti, "min") == 1
        return 1
    end
    if tok_eq(src, T, ti, "max") == 1
        return 1
    end
    if tok_eq(src, T, ti, "pow") == 1
        return 1
    end
    if tok_eq(src, T, ti, "tostr") == 1
        return 1
    end
    if tok_eq(src, T, ti, "itos") == 1
        return 1
    end
    if tok_eq(src, T, ti, "tonum") == 1
        return 1
    end
    if tok_eq(src, T, ti, "chr") == 1
        return 1
    end
    if tok_eq(src, T, ti, "log") == 1
        return 1
    end
    if tok_eq(src, T, ti, "relu") == 1
        return 1
    end
    if tok_eq(src, T, ti, "argmax") == 1
        return 1
    end
    if tok_eq(src, T, ti, "argmaxrow") == 1
        return 1
    end
    if tok_eq(src, T, ti, "read_text") == 1
        return 1
    end
    if tok_eq(src, T, ti, "write_text") == 1
        return 1
    end
    if tok_eq(src, T, ti, "append_text") == 1
        return 1
    end
    return 0
end

func sym_find(src, T, S, ti)
    let st = at(T, 400000 + ti, 0)
    let ln = at(T, 600000 + ti, 0)
    let i = at(S, 5, 0)
    let n = at(S, 4, 0)
    while i < n
        if at(S, 8256 + i, 0) == ln
            let j = 0
            let ok = 1
            while j < ln
                if at(src, at(S, 64 + i, 0) + j, 0) != at(src, st + j, 0)
                    let ok = 0
                end
                let j = j + 1
            end
            if ok == 1
                return at(S, 16448 + i, 0)
            end
        end
        let i = i + 1
    end
    return 0 - 1
end

func sym_add(T, S, ti)
    let n = at(S, 4, 0)
    let slot = at(S, 6, 0)
    let st = at(T, 400000 + ti, 0)
    let ln = at(T, 600000 + ti, 0)
    let S = setat(S, 64 + n, 0, st)
    let S = setat(S, 8256 + n, 0, ln)
    let S = setat(S, 16448 + n, 0, slot)
    let S = setat(S, 4, 0, n + 1)
    let S = setat(S, 6, 0, slot + 1)
    return slot
end

func sym_decl(src, T, S, ti)
    let slot = sym_find(src, T, S, ti)
    if slot < 0
        let slot = sym_add(T, S, ti)
    end
    return slot
end

func add_const(T, S, ti)
    let n = at(S, 9, 0)
    let S = setat(S, 24640 + n, 0, at(T, 400000 + ti, 0))
    let S = setat(S, 41024 + n, 0, at(T, 600000 + ti, 0))
    let S = setat(S, 9, 0, n + 1)
    return n
end

func add_str(T, S, ti)
    let n = at(S, 10, 0)
    let S = setat(S, 57408 + n, 0, at(T, 400000 + ti, 0))
    let S = setat(S, 73792 + n, 0, at(T, 600000 + ti, 0))
    let S = setat(S, 10, 0, n + 1)
    return n
end

func new_label(S)
    let n = at(S, 8, 0)
    let S = setat(S, 8, 0, n + 1)
    return n
end

func fout(h, s)
    let n = blen(s)
    let i = 0
    while i < n
        let c = bchr(s, i)
        if c == 92
            if i + 1 < n
                if bchr(s, i + 1) == 110
                    let r = fputc(h, 10)
                    let i = i + 1
                else
                    let r = fputc(h, c)
                end
            else
                let r = fputc(h, c)
            end
        else
            let r = fputc(h, c)
        end
        let i = i + 1
    end
    return 0
end

func eout(S, s)
    let r = fout(at(S, 1, 0), s)
    return 0
end

func eoutc(S, c)
    let r = fputc(at(S, 1, 0), c)
    return 0
end

func eouti(S, x)
    let r = fputi(at(S, 1, 0), x)
    return 0
end

func eout_tok(src, T, S, ti)
    let st = at(T, 400000 + ti, 0)
    let ln = at(T, 600000 + ti, 0)
    let j = 0
    while j < ln
        let r = fputc(at(S, 1, 0), at(src, st + j, 0))
        let j = j + 1
    end
    return 0
end

func eout_pref(src, T, S, prefix, ti)
    let r = eout(S, prefix)
    let r2 = eout_tok(src, T, S, ti)
    return 0
end

func elabel(S, prefix, n)
    let r = eout(S, prefix)
    let r2 = eouti(S, n)
    let r3 = eoutc(S, 58)
    let r4 = eoutc(S, 10)
    return 0
end

func emit_reg(S, k)
    if k == 0
        let r = eout(S, "rdi")
    else
        if k == 1
            let r = eout(S, "rsi")
        else
            if k == 2
                let r = eout(S, "rdx")
            else
                if k == 3
                    let r = eout(S, "rcx")
                else
                    if k == 4
                        let r = eout(S, "r8")
                    else
                        let r = eout(S, "r9")
                    end
                end
            end
        end
    end
    return 0
end

func emit_dq(src, S, st, ln)
    let dot = 0
    let epos = 0 - 1
    let j = 0
    while j < ln
        let c = at(src, st + j, 0)
        if c == 46
            let dot = 1
        end
        if c == 101
            if epos < 0
                let epos = j
            end
        end
        if c == 69
            if epos < 0
                let epos = j
            end
        end
        let j = j + 1
    end
    if dot == 1
        let j = 0
        while j < ln
            let r = eoutc(S, at(src, st + j, 0))
            let j = j + 1
        end
    else
        if epos >= 0
            let j = 0
            while j < epos
                let r = eoutc(S, at(src, st + j, 0))
                let j = j + 1
            end
            let r = eout(S, ".0")
            let j = epos
            while j < ln
                let r2 = eoutc(S, at(src, st + j, 0))
                let j = j + 1
            end
        else
            let j = 0
            while j < ln
                let r = eoutc(S, at(src, st + j, 0))
                let j = j + 1
            end
            let r = eout(S, ".0")
        end
    end
    return 0
end

func emit_consts(src, T, S)
    let n = at(S, 9, 0)
    let i = 0
    while i < n
        let r = eout(S, "cst_")
        let r2 = eouti(S, i)
        let r3 = eout(S, ":\n    dq ")
        emit_dq(src, S, at(S, 24640 + i, 0), at(S, 41024 + i, 0))
        let r4 = eoutc(S, 10)
        let i = i + 1
    end
    return 0
end

func emit_strs(src, T, S)
    let n = at(S, 10, 0)
    let i = 0
    while i < n
        let r = eout(S, "str_")
        let r2 = eouti(S, i)
        let r3 = eout(S, ":\n    dq ")
        let ln = at(S, 73792 + i, 0)
        let st = at(S, 57408 + i, 0)
        let r4 = eouti(S, ln)
        let r5 = eout(S, "\n    db ")
        let j = 0
        while j < ln
            let r6 = eouti(S, at(src, st + j, 0))
            let r7 = eoutc(S, 44)
            let j = j + 1
        end
        let r8 = eoutc(S, 48)
        let r9 = eoutc(S, 10)
        let i = i + 1
    end
    return 0
end

func gen_primary(src, T, S)
    let k = tk_kind(T, S)
    if k == 1
        let n = add_const(T, S, at(S, 12, 0))
        let r = eout(S, "    movsd xmm0,[rel cst_")
        let r2 = eouti(S, n)
        let r3 = eout(S, "]\n")
        adv(S)
        return 0
    end
    if k == 4
        let n = add_str(T, S, at(S, 12, 0))
        let r = eout(S, "    lea rax,[rel str_")
        let r2 = eouti(S, n)
        let r3 = eout(S, "]\n")
        let r4 = eout(S, "    movq xmm0,rax\n")
        adv(S)
        return 0
    end
    if k == 2
        let ti = at(S, 12, 0)
        if at(T, ti + 1, 0) == 3
            if at(src, at(T, 400000 + ti + 1, 0), 0) == 40
                gen_call(src, T, S)
                return 0
            end
        end
        let slot = sym_find(src, T, S, ti)
        if slot >= 0
            if at(S, 7, 0) == 1
                let off = 8 * (slot + 1)
                let r = eout(S, "    movsd xmm0,[rbp-")
                let r2 = eouti(S, off)
                let r3 = eout(S, "]\n")
            else
                let off = 8 * slot
                let r = eout(S, "    movsd xmm0,[rel g+")
                let r2 = eouti(S, off)
                let r3 = eout(S, "]\n")
            end
        end
        adv(S)
        return 0
    end
    if k == 3
        if cur_byte(src, T, S) == 40
            adv(S)
            gen_expr(src, T, S)
            if is_rparen(src, T, S) == 1
                adv(S)
            end
        else
            adv(S)
        end
        return 0
    end
    adv(S)
    return 0
end

func gen_call(src, T, S)
    let nti = at(S, 12, 0)
    adv(S)
    adv(S)
    let nargs = 0
    if is_rparen(src, T, S) == 0
        while 1
            gen_expr(src, T, S)
            let r = eout(S, "    sub rsp,8\n")
            let r2 = eout(S, "    movsd [rsp],xmm0\n")
            let nargs = nargs + 1
            if is_comma(src, T, S) == 1
                adv(S)
            else
                break
            end
        end
    end
    if is_rparen(src, T, S) == 1
        adv(S)
    end
    let k = 0
    while k < nargs
        let r = eout(S, "    movsd xmm0,[rsp+")
        let r2 = eouti(S, 8 * (nargs - 1 - k))
        let r3 = eout(S, "]\n")
        let r4 = eout(S, "    movq ")
        let r5 = emit_reg(S, k)
        let r6 = eout(S, ",xmm0\n")
        let k = k + 1
    end
    if nargs > 0
        let r = eout(S, "    add rsp,")
        let r2 = eouti(S, 8 * nargs)
        let r3 = eout(S, "\n")
    end
    if is_builtin(src, T, S, nti) == 1
        let r = eout_pref(src, T, S, "    call rt_", nti)
    else
        let r = eout_pref(src, T, S, "    call uf_", nti)
    end
    let r = eout(S, "\n")
    let r = eout(S, "    movq xmm0,rax\n")
    return 0
end

func gen_unary(src, T, S)
    if tk_kind(T, S) == 3
        if cur_byte(src, T, S) == 45
            adv(S)
            gen_unary(src, T, S)
            let r = eout(S, "    mov rax,0x8000000000000000\n")
            let r2 = eout(S, "    movq xmm1,rax\n")
            let r3 = eout(S, "    xorpd xmm0,xmm1\n")
            return 0
        end
    end
    gen_primary(src, T, S)
    return 0
end

func gen_mul(src, T, S)
    gen_unary(src, T, S)
    while 1
        if tk_kind(T, S) != 3
            break
        end
        let op = cur_byte(src, T, S)
        if op != 42
            if op != 47
                if op != 37
                    break
                end
            end
        end
        adv(S)
        let r = eout(S, "    sub rsp,16\n")
        let r2 = eout(S, "    movsd [rsp],xmm0\n")
        gen_unary(src, T, S)
        let r3 = eout(S, "    movsd xmm1,xmm0\n")
        let r4 = eout(S, "    movsd xmm0,[rsp]\n")
        let r5 = eout(S, "    add rsp,16\n")
        if op == 42
            let r6 = eout(S, "    mulsd xmm0,xmm1\n")
        else
            if op == 47
                let r7 = eout(S, "    divsd xmm0,xmm1\n")
            else
                let r8 = eout(S, "    movq rdi,xmm0\n")
                let r9 = eout(S, "    movq rsi,xmm1\n")
                let r10 = eout(S, "    call rt_mod\n")
                let r11 = eout(S, "    movq xmm0,rax\n")
            end
        end
    end
    return 0
end

func gen_add(src, T, S)
    gen_mul(src, T, S)
    while 1
        if tk_kind(T, S) != 3
            break
        end
        let op = cur_byte(src, T, S)
        if op != 43
            if op != 45
                break
            end
        end
        adv(S)
        let r = eout(S, "    sub rsp,16\n")
        let r2 = eout(S, "    movsd [rsp],xmm0\n")
        gen_mul(src, T, S)
        let r3 = eout(S, "    movsd xmm1,xmm0\n")
        let r4 = eout(S, "    movsd xmm0,[rsp]\n")
        let r5 = eout(S, "    add rsp,16\n")
        if op == 43
            let r6 = eout(S, "    addsd xmm0,xmm1\n")
        else
            let r7 = eout(S, "    subsd xmm0,xmm1\n")
        end
    end
    return 0
end

func gen_cmp(src, T, S)
    gen_add(src, T, S)
    while 1
        if tk_kind(T, S) != 3
            break
        end
        let c = cur_byte(src, T, S)
        let op = 0
        if c == 60
            adv(S)
            let op = 1
            if tk_kind(T, S) == 3
                if cur_byte(src, T, S) == 61
                    adv(S)
                    let op = 2
                end
            end
        else
            if c == 62
                adv(S)
                let op = 3
                if tk_kind(T, S) == 3
                    if cur_byte(src, T, S) == 61
                        adv(S)
                        let op = 4
                    end
                end
            else
                if c == 61
                    adv(S)
                    if tk_kind(T, S) == 3
                        if cur_byte(src, T, S) == 61
                            adv(S)
                            let op = 5
                        end
                    end
                else
                    if c == 33
                        adv(S)
                        if tk_kind(T, S) == 3
                            if cur_byte(src, T, S) == 61
                                adv(S)
                                let op = 6
                            end
                        end
                    else
                        break
                    end
                end
            end
        end
        if op != 0
            let r = eout(S, "    sub rsp,16\n")
            let r2 = eout(S, "    movsd [rsp],xmm0\n")
            gen_add(src, T, S)
            let r3 = eout(S, "    movsd xmm1,xmm0\n")
            let r4 = eout(S, "    movsd xmm0,[rsp]\n")
            let r5 = eout(S, "    add rsp,16\n")
            let r6 = eout(S, "    ucomisd xmm0,xmm1\n")
            if op == 1
                let r7 = eout(S, "    setb al\n")
            else
                if op == 2
                    let r8 = eout(S, "    setbe al\n")
                else
                    if op == 3
                        let r9 = eout(S, "    seta al\n")
                    else
                        if op == 4
                            let r10 = eout(S, "    setae al\n")
                        else
                            if op == 5
                                let r11 = eout(S, "    sete al\n")
                            else
                                let r12 = eout(S, "    setne al\n")
                            end
                        end
                    end
                end
            end
            let r13 = eout(S, "    movzx eax,al\n")
            let r14 = eout(S, "    cvtsi2sd xmm0,eax\n")
        end
    end
    return 0
end

func gen_expr(src, T, S)
    gen_cmp(src, T, S)
    return 0
end

func gen_let(src, T, S)
    adv(S)
    let nti = at(S, 12, 0)
    adv(S)
    if tk_kind(T, S) == 3
        adv(S)
    end
    let slot = sym_decl(src, T, S, nti)
    gen_expr(src, T, S)
    if at(S, 7, 0) == 1
        let off = 8 * (slot + 1)
        let r = eout(S, "    movsd [rbp-")
        let r2 = eouti(S, off)
        let r3 = eout(S, "],xmm0\n")
    else
        let off = 8 * slot
        let r = eout(S, "    movsd [rel g+")
        let r2 = eouti(S, off)
        let r3 = eout(S, "],xmm0\n")
    end
    if tk_kind(T, S) == 5
        adv(S)
    end
    return 0
end

func gen_print(src, T, S)
    adv(S)
    while 1
        if tk_kind(T, S) == 4
            let n = add_str(T, S, at(S, 12, 0))
            let r = eout(S, "    lea rdi,[rel str_")
            let r2 = eouti(S, n)
            let r3 = eout(S, "]\n")
            let r4 = eout(S, "    call rt_print_str\n")
            adv(S)
        else
            if tk_kind(T, S) == 6
                break
            end
            if tk_kind(T, S) == 5
                break
            end
            gen_expr(src, T, S)
            let r = eout(S, "    movq rdi,xmm0\n")
            let r2 = eout(S, "    call rt_print_num\n")
        end
        if is_comma(src, T, S) == 1
            adv(S)
            let rsp = eout(S, "    call rt_print_space\n")
        else
            break
        end
    end
    let r = eout(S, "    call rt_print_nl\n")
    if tk_kind(T, S) == 5
        adv(S)
    end
    return 0
end

func gen_if(src, T, S)
    adv(S)
    let lfalse = new_label(S)
    let lend = new_label(S)
    gen_expr(src, T, S)
    let r = eout(S, "    pxor xmm1,xmm1\n")
    let r2 = eout(S, "    ucomisd xmm0,xmm1\n")
    let r3 = eout(S, "    je L")
    let r4 = eouti(S, lfalse)
    let r5 = eout(S, "\n")
    gen_block(src, T, S)
    if tk_kind(T, S) == 2
        if kw2(src, T, at(S, 12, 0), "else", "иначе") == 1
            adv(S)
            let r6 = eout(S, "    jmp L")
            let r7 = eouti(S, lend)
            let r8 = eout(S, "\n")
            elabel(S, "L", lfalse)
            gen_block(src, T, S)
            if tk_kind(T, S) == 2
                if kw2(src, T, at(S, 12, 0), "end", "конец") == 1
                    adv(S)
                end
            end
            elabel(S, "L", lend)
            return 0
        end
    end
    if tk_kind(T, S) == 2
        if kw2(src, T, at(S, 12, 0), "end", "конец") == 1
            adv(S)
        end
    end
    elabel(S, "L", lfalse)
    return 0
end

func gen_while(src, T, S)
    adv(S)
    let lstart = new_label(S)
    let lend = new_label(S)
    let ln = at(S, 11, 0)
    let S = setat(S, 90176 + ln, 0, lend)
    let S = setat(S, 11, 0, ln + 1)
    elabel(S, "L", lstart)
    gen_expr(src, T, S)
    let r = eout(S, "    pxor xmm1,xmm1\n")
    let r2 = eout(S, "    ucomisd xmm0,xmm1\n")
    let r3 = eout(S, "    je L")
    let r4 = eouti(S, lend)
    let r5 = eout(S, "\n")
    gen_block(src, T, S)
    if tk_kind(T, S) == 2
        if kw2(src, T, at(S, 12, 0), "end", "конец") == 1
            adv(S)
        end
    end
    let r6 = eout(S, "    jmp L")
    let r7 = eouti(S, lstart)
    let r8 = eout(S, "\n")
    elabel(S, "L", lend)
    let S = setat(S, 11, 0, ln)
    return 0
end

func gen_block(src, T, S)
    while 1
        if tk_kind(T, S) == 6
            break
        end
        if tk_kind(T, S) == 2
            if kw2(src, T, at(S, 12, 0), "end", "конец") == 1
                break
            end
            if kw2(src, T, at(S, 12, 0), "else", "иначе") == 1
                break
            end
        end
        gen_stmt(src, T, S)
    end
    return 0
end

func gen_stmt(src, T, S)
    let k = tk_kind(T, S)
    if k == 5
        adv(S)
        return 0
    end
    if k == 6
        return 0
    end
    if k == 2
        let ti = at(S, 12, 0)
        if kw2(src, T, ti, "let", "пусть") == 1
            gen_let(src, T, S)
            return 0
        end
        if kw2(src, T, ti, "print", "печать") == 1
            gen_print(src, T, S)
            return 0
        end
        if kw2(src, T, ti, "if", "если") == 1
            gen_if(src, T, S)
            return 0
        end
        if kw2(src, T, ti, "while", "пока") == 1
            gen_while(src, T, S)
            return 0
        end
        if kw2(src, T, ti, "break", "стоп") == 1
            let ln = at(S, 11, 0)
            if ln > 0
                let r = eout(S, "    jmp L")
                let r2 = eouti(S, at(S, 90176 + ln - 1, 0))
                let r3 = eout(S, "\n")
            end
            adv(S)
            if tk_kind(T, S) == 5
                adv(S)
            end
            return 0
        end
        if kw2(src, T, ti, "return", "вернуть") == 1
            adv(S)
            gen_expr(src, T, S)
            let r = eout(S, "    movq rax,xmm0\n")
            let r2 = eout(S, "    leave\n")
            let r3 = eout(S, "    ret\n")
            if tk_kind(T, S) == 5
                adv(S)
            end
            return 0
        end
    end
    gen_expr(src, T, S)
    if tk_kind(T, S) == 5
        adv(S)
    end
    return 0
end

func gen_func(src, T, S)
    adv(S)
    let nti = at(S, 12, 0)
    adv(S)
    if is_lparen(src, T, S) == 1
        adv(S)
    end
    let S = setat(S, 1, 0, at(S, 3, 0))
    let r = eout_pref(src, T, S, "uf_", nti)
    let r2 = eout(S, ":\n")
    let r3 = eout(S, "    push rbp\n")
    let r4 = eout(S, "    mov rbp,rsp\n")
    let r5 = eout(S, "    sub rsp,4096\n")
    let S = setat(S, 7, 0, 1)
    let S = setat(S, 5, 0, at(S, 4, 0))
    let S = setat(S, 6, 0, 0)
    let pi = 0
    while 1
        if is_rparen(src, T, S) == 1
            break
        end
        if tk_kind(T, S) == 6
            break
        end
        let pti = at(S, 12, 0)
        let slot = sym_add(T, S, pti)
        let off = 8 * (slot + 1)
        let r6 = eout(S, "    mov [rbp-")
        let r7 = eouti(S, off)
        let r8 = eout(S, "],")
        let r9 = emit_reg(S, pi)
        let r10 = eout(S, "\n")
        adv(S)
        let pi = pi + 1
        if is_comma(src, T, S) == 1
            adv(S)
        end
    end
    if is_rparen(src, T, S) == 1
        adv(S)
    end
    if tk_kind(T, S) == 5
        adv(S)
    end
    gen_block(src, T, S)
    if tk_kind(T, S) == 2
        if kw2(src, T, at(S, 12, 0), "end", "конец") == 1
            adv(S)
        end
    end
    let r11 = eout(S, "    xor eax,eax\n")
    let r12 = eout(S, "    leave\n")
    let r13 = eout(S, "    ret\n")
    let S = setat(S, 7, 0, 0)
    let S = setat(S, 4, 0, at(S, 5, 0))
    let S = setat(S, 6, 0, 0)
    let S = setat(S, 1, 0, at(S, 2, 0))
    return 0
end

func gen_program(src, T, S)
    while 1
        if tk_kind(T, S) == 6
            break
        end
        if tk_kind(T, S) == 5
            adv(S)
        else
            if tk_kind(T, S) == 2
                if kw2(src, T, at(S, 12, 0), "func", "функция") == 1
                    gen_func(src, T, S)
                else
                    gen_stmt(src, T, S)
                end
            else
                gen_stmt(src, T, S)
            end
        end
    end
    return 0
end

let inp = arg(0)
let outp = arg(1)
let src = readfile(inp)
let T = zeros(800000, 1)
let S = zeros(90432, 1)
let S = setat(S, 6, 0, 0)
let S = setat(S, 5, 0, 0)
let S = setat(S, 8, 0, 0)
let S = setat(S, 12, 0, 0)
let S = setat(S, 7, 0, 0)
let S = setat(S, 11, 0, 0)
let S = setat(S, 9, 0, 0)
let S = setat(S, 10, 0, 0)
let hmain = fopen("/tmp/neiro_nc_main.asm")
let hfunc = fopen("/tmp/neiro_nc_funcs.asm")
let S = setat(S, 1, 0, hmain)
let S = setat(S, 2, 0, hmain)
let S = setat(S, 3, 0, hfunc)
fout(hfunc, "section .text\n")
fout(hmain, "section .text\n")
fout(hmain, "global _start\n")
fout(hmain, "_start:\n")
fout(hmain, "    mov [rel rt_saved_sp], rsp\n")
fout(hmain, "    mov rcx, [rsp]\n")
fout(hmain, "    mov [rel rt_argc_v], rcx\n")
fout(hmain, "    lea rax, [rsp + 8]\n")
fout(hmain, "    mov [rel rt_argv_base], rax\n")
fout(hmain, "    lea rax, [rsp + 8 + rcx*8 + 8]\n")
fout(hmain, "    mov [rel rt_envp], rax\n")
lex(src, T, S)
gen_program(src, T, S)
fout(hmain, "    mov rax,60\n")
fout(hmain, "    xor edi,edi\n")
fout(hmain, "    syscall\n")
fout(hmain, "section .rodata\n")
emit_consts(src, T, S)
emit_strs(src, T, S)
fout(hmain, "section .bss\n")
fout(hmain, "g: resq 4096\n")
fclose(hmain)
fclose(hfunc)
let hb = fopen("/tmp/neiro_nc_build.sh")
fout(hb, "#!/bin/sh\n")
fout(hb, "cat asm/rt_self.asm /tmp/neiro_nc_main.asm /tmp/neiro_nc_funcs.asm > /tmp/neiro_nc_gen.asm\n")
fout(hb, "nasm -f elf64 -o /tmp/neiro_nc_gen.o /tmp/neiro_nc_gen.asm && ld -o '")
fputs(hb, outp)
fout(hb, "' /tmp/neiro_nc_gen.o\n")
fclose(hb)
exec("sh /tmp/neiro_nc_build.sh")
