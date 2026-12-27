// MIT License, see LICENSE
// Pointer arithmetic scales the increment by the pointed-to type. The
// generic GNU atomic builtins instead interpret it as a byte offset. A
// mixed floating/integral operation must also convert after the addition.
static constexpr StringView omp_atomic_prelude = R"(
template<bool Sub, bool Post, class T, class U>
static auto __ftl_omp_atomic_delta(T* p, U d, int order, int failure) {
    using N = std::remove_cv_t<T>;
    if constexpr (std::is_integral_v<N> && std::is_integral_v<U> && !std::is_same_v<N,bool>) {
        if constexpr (Sub && Post) return __atomic_fetch_sub(p,d,order);
        else if constexpr (Sub) return __atomic_sub_fetch(p,d,order);
        else if constexpr (Post) return __atomic_fetch_add(p,d,order);
        else return __atomic_add_fetch(p,d,order);
    } else {
        N prev = __atomic_load_n(p,failure), next;
        do {
            if constexpr (Sub) next = prev - d;
            else next = prev + d;
        } while (!__atomic_compare_exchange_n(p,&prev,next,false,order,failure));
        return Post ? prev : next;
    }
}
)";

// OpenMP atomic accesses must interoperate with other translation units.
// Use aligned scalar loads/stores and locked RMW/CAS, including floating
// point operations. A separate critical section would not be atomic with
// a neighbouring GCC-generated operation on the same object.
template<class Emit, class Group, class Statement>
static void omp_atomic(const Vec<Token>& in, usize& i, u32 end, SrcLoc loc,
                       Vec<Token>& out, Emit& emit, Group& group, Statement& statement,
                       OmpRequirements& requirements) {
    auto at = [&](usize k) { return k < in.size() ? in[k].kind : Tok::Eof; };
    auto word = [&](StringView s) { return at(i) == Tok::Ident && interner().name(in[i].sym) == s; };
    auto fail = [&]() { fatal(loc, "invalid OpenMP atomic statement"); };
    struct Span {
        usize first, last;
        usize size() const { return last - first; }
        bool empty() const { return first == last; }
    };
    auto copy = [&](Span a) {
        if (a.first >= a.last || a.last > in.size()) fail();
        out.insert(out.end(), in.begin()+a.first, in.begin()+a.last);
    };
    auto strip = [&](Span a) {
        while (a.size() > 1 && at(a.first) == Tok::LParen && group(a.first) == a.last)
            ++a.first, --a.last;
        return a;
    };
    auto same = [&](Span a, Span b) {
        a = strip(a);
        b = strip(b);
        if (a.size() != b.size()) return false;
        for (usize k = 0; k < a.size(); ++k) {
            const Token& x = in[a.first+k];
            const Token& y = in[b.first+k];
            if (x.kind != y.kind || (x.kind == Tok::Ident && x.sym != y.sym)
                || (x.kind == Tok::IntLit && x.ival != y.ival)) return false;
        }
        return true;
    };
    auto find = [&](Span a, Tok k) {
        for (usize p = a.first; p < a.last;) {
            Tok t = at(p);
            if (t == k) return p;
            p = t == Tok::LParen || t == Tok::LBrack || t == Tok::LBrace ? group(p) : p+1;
        }
        return a.last;
    };
    auto stm = [&](usize& p) {
        usize first = p;
        p = statement(statement, p, 0);
        usize last = p;
        if (at(first) == Tok::LBrace) ++first, --last;
        if (last <= first || (at(first) != Tok::KwIf && at(last-1) != Tok::Semi)) fail();
        return Span{first,last-1};
    };
    enum Mode { Update, Read, Write };
    Mode mode = Update;
    bool specified = false, capture = false, compare = false, weak = false, hint = false;
    int order = -1, failure = -1;
    auto ordering = [&]() {
        return word("seq_cst") ? 5 : word("acq_rel") ? 4 : word("release") ? 3
             : word("acquire") ? 2 : word("relaxed") ? 0 : -1;
    };
    emit("{");
    while (at(i) != Tok::Ident || in[i].sym != end) {
        if (!specified && (word("read") || word("write") || word("update"))) {
            specified = true;
            mode = word("read") ? Read : word("write") ? Write : Update;
        } else if (!capture && word("capture")) capture = true;
        else if (!compare && word("compare")) compare = true;
        else if (!weak && word("weak")) weak = true;
        else if (!hint && word("hint") && at(i+1) == Tok::LParen) {
            hint = true;
            usize p = group(i+1)-1;
            emit("static_assert((");
            copy({i+2,p});
            emit(") >= 0, \"invalid OpenMP atomic hint\");");
            i = p;
        } else if (failure < 0 && word("fail") && at(i+1) == Tok::LParen) {
            i += 2;
            failure = ordering();
            if ((failure != 5 && failure != 2 && failure != 0) || at(++i) != Tok::RParen) fail();
        } else if (order < 0 && ordering() >= 0) order = ordering();
        else fatal(loc, "invalid OpenMP atomic clause");
        ++i;
        if (at(i) == Tok::Comma && at(++i) == Tok::Ident && in[i].sym == end) fail();
    }
    ++i;
    if ((specified && (capture || compare)) || (!compare && (weak || failure >= 0))
        || (mode == Read && (order == 3 || order == 4))
        || (mode == Write && (order == 2 || order == 4)))
        fatal(loc, "incompatible OpenMP atomic clauses");
    if (order < 0) {
        requirements.implicit_atomic = true;
        order = requirements.order;
        if (order == 4 && mode != Update) order = mode == Read ? 2 : 3;
    }
    if (failure < 0) failure = order == 3 ? 0 : order == 4 ? 2 : order;
    String mo = std::to_string(order), fm = std::to_string(failure);

    Span s{}, x{}, value{}, dst{}, result{}, expected{}, on_fail{};
    bool post = false, reverse = false;
    Tok op = Tok::Eof;
    auto assign = [&](Span a, Span& lhs, Span& rhs) {
        usize k = find(a, Tok::Assign);
        if (k == a.first || k+1 >= a.last) fail();
        lhs = {a.first,k};
        rhs = strip({k+1,a.last});
    };
    bool pair = capture && at(i) == Tok::LBrace;
    if (pair) {
        ++i;
        Span a = stm(i), b = stm(i);
        if (at(i++) != Tok::RBrace) fail();
        // In a compare-capture, the first assignment can record whether
        // the exchange succeeded instead of a snapshot of the object.
        if (compare && at(b.first) == Tok::KwIf && find(a,Tok::Assign) < a.last) {
            Span left{}, right{};
            assign(a,left,right);
            if (find(right,Tok::EqEq) < right.last) result = left, expected = right;
        }
        if (!result.empty()) s = b;
        else {
            auto try_capture = [&](Span a, Span b, bool before) {
                if (at(a.first) == Tok::KwIf || find(a,Tok::Assign) == a.last) return false;
                Span dest{}, source{};
                assign(a,dest,source);
                if (at(b.first) == Tok::KwIf) {
                    if (!compare) return false;
                } else {
                    usize k = b.first + (at(b.first) == Tok::PlusPlus || at(b.first) == Tok::MinusMinus);
                    if (k+source.size() >= b.last || !same(source,{k,k+source.size()})) return false;
                }
                s = b, x = source, dst = dest, post = before;
                return true;
            };
            if (!try_capture(a,b,true) && !try_capture(b,a,false)) fail();
        }
    } else if (compare && at(i) == Tok::KwIf) {
        usize start = i++;
        if (at(i) != Tok::LParen) fail();
        i = group(i);
        usize stop = statement(statement, i, 0);
        s = {start,stop-1};
        i = stop;
        if (at(i) == Tok::KwElse && capture) {
            ++i;
            Span bad = stm(i);
            assign(bad,on_fail,x);
        } else if (capture) fail();
    } else {
        if (at(i) == Tok::LBrace) fail();
        s = stm(i);
        if (capture) {
            Span rhs{};
            assign(s,dst,rhs);
            s = rhs;
        }
    }
    if (s.empty()) fail();
    auto object = [&](Span actual) {
        if (!x.empty() && !same(x,actual)) fatal(loc, "mismatched OpenMP atomic objects");
        x = strip(actual);
    };
    bool exchange = false;
    auto assignment = [&](Span a) {
        usize k = a.last;
        for (Tok t : {Tok::Assign, Tok::PlusEq, Tok::MinusEq, Tok::StarEq, Tok::SlashEq, Tok::AmpEq,
                      Tok::PipeEq, Tok::CaretEq, Tok::ShlEq, Tok::ShrEq}) k = min(k,find(a,t));
        return k;
    };
    if (mode == Read) assign(s,dst,x);
    else if (mode == Write) assign(s,x,value);
    else if (compare) {
        Span cond{}, lhs{}, rhs{};
        if (at(s.first) == Tok::KwIf) {
            if (at(s.first+1) != Tok::LParen) fail();
            usize p = group(s.first+1);
            cond = strip({s.first+2,p-1});
            if (!result.empty()) {
                if (!same(cond,result)) fail();
                cond = expected;
            }
            Span update = stm(p);
            if (p != s.last+1) fail();
            assign(update,lhs,value);
        } else {
            assign(s,lhs,rhs);
            usize q = find(rhs, Tok::Question), colon = find(rhs, Tok::Colon);
            if (q >= colon || colon >= rhs.last || !same({colon+1,rhs.last},lhs)) fail();
            cond = strip({rhs.first,q});
            value = strip({q+1,colon});
        }
        object(lhs);
        usize k = find(cond, Tok::EqEq);
        if (k == cond.last) k = find(cond, Tok::Lt);
        if (k == cond.last) k = find(cond, Tok::Gt);
        if (k == cond.last || k == cond.first || k+1 == cond.last) fail();
        op = at(k);
        Span a{cond.first,k}, b{k+1,cond.last};
        if (same(a,x)) expected = b;
        else if (same(b,x)) expected = a, reverse = true;
        else fail();
        if (op != Tok::EqEq && (weak || !result.empty() || !on_fail.empty() || !same(value,expected))) fail();
    } else if (at(s.first) == Tok::PlusPlus || at(s.first) == Tok::MinusMinus) {
        op = at(s.first);
        object({s.first+1,s.last});
    } else if ((at(s.last-1) == Tok::PlusPlus || at(s.last-1) == Tok::MinusMinus) && assignment(s) == s.last) {
        op = at(s.last-1);
        object({s.first,s.last-1});
        if (x.empty()) fail();
        if (!pair) post = true;
    } else {
        usize k = assignment(s);
        if (k == s.first || k+1 >= s.last) fail();
        object({s.first,k});
        op = at(k);
        value = strip({k+1,s.last});
        if (op == Tok::Assign) {
            usize n = x.size();
            if (value.size() > n+1 && same(x,{value.first,value.first+n})) {
                op = at(value.first+n);
                value.first += n+1;
            } else if (value.size() > n+1 && same(x,{value.last-n,value.last})) {
                op = at(value.last-n-1);
                value.last -= n+1;
                reverse = true;
            } else if (!dst.empty() && post) exchange = true;
            else fail();
        }
    }
    if (x.empty() || (!dst.empty() && same(x,dst))) fail();
    if (find(x,Tok::Semi) != x.last || find(x,Tok::Comma) != x.last) fail();
    bool c = !lex_options.cxx;
    emit(c ? "__auto_type __ftl_ap = &(" : "auto* __ftl_ap = &(");
    copy(x);
    if (c) emit("); typedef typeof_unqual(*__ftl_ap) __ftl_at;");
    else emit("); using __ftl_at = std::remove_cv_t<std::remove_reference_t<decltype(*__ftl_ap)>>;"
         "static_assert(std::is_scalar_v<__ftl_at>, \"expected a scalar OpenMP atomic object\");");
    if (mode == Read) {
        if (c) emit("__ftl_at __ftl_load; __atomic_load(__ftl_ap,&__ftl_load," + mo + ");");
        copy(dst);
        emit(c ? "= __ftl_load; }" : "= __atomic_load_n(__ftl_ap," + mo + "); }");
        return;
    }
    if (mode == Write) {
        emit(c ? "__ftl_at __ftl_store = (" : "__atomic_store_n(__ftl_ap, (");
        copy(value);
        emit(c ? "); __atomic_store(__ftl_ap,&__ftl_store," + mo + "); }" : ")," + mo + "); }");
        return;
    }
    if (compare && op == Tok::EqEq) {
        emit("__ftl_at __ftl_old = (");
        copy(expected);
        emit("), __ftl_new = (");
        copy(value);
        emit(c ? "); _Bool __ftl_ok = __atomic_compare_exchange(__ftl_ap, &__ftl_old, &__ftl_new, "
               : "); bool __ftl_ok = __atomic_compare_exchange_n(__ftl_ap, &__ftl_old, __ftl_new, ");
        emit(std::to_string(int(weak)) + ", " + mo + ", " + fm + ");");
        if (!result.empty()) {
            copy(result);
            emit("= __ftl_ok;");
        }
        if (!on_fail.empty()) {
            emit("if (!__ftl_ok)");
            copy(on_fail);
            emit("= __ftl_old;");
        }
        if (!dst.empty()) {
            copy(dst);
            emit(post ? "= __ftl_old;" : "= __ftl_ok ? __ftl_new : __ftl_old;");
        }
        emit("}");
        return;
    }
    String sign;
    switch (op) {
        case Tok::Plus: case Tok::PlusEq: case Tok::PlusPlus: sign = "+"; break;
        case Tok::Minus: case Tok::MinusEq: case Tok::MinusMinus: sign = "-"; break;
        case Tok::Star: case Tok::StarEq: sign = "*"; break;
        case Tok::Slash: case Tok::SlashEq: sign = "/"; break;
        case Tok::Amp: case Tok::AmpEq: sign = "&"; break;
        case Tok::Pipe: case Tok::PipeEq: sign = "|"; break;
        case Tok::Caret: case Tok::CaretEq: sign = "^"; break;
        case Tok::Shl: case Tok::ShlEq: sign = "<<"; break;
        case Tok::Shr: case Tok::ShrEq: sign = ">>"; break;
        case Tok::Lt: case Tok::Gt: sign = op == Tok::Lt ? "<" : ">"; break;
        default: if (!exchange) fail();
    }
    emit(c ? "__auto_type __ftl_arg = (" : "auto __ftl_arg = (");
    if (value.empty()) emit("1");
    else copy(value);
    emit(");");
    if (exchange) {
        if (c) emit("__ftl_at __ftl_swap = __ftl_arg, __ftl_prev;"
                    "__atomic_exchange(__ftl_ap,&__ftl_swap,&__ftl_prev," + mo + ");");
        copy(dst);
        emit(c ? "= __ftl_prev; }" : "= __atomic_exchange_n(__ftl_ap, __ftl_arg, " + mo + "); }");
        return;
    }
    String fetch = sign == "+" ? "add" : sign == "-" ? "sub" : sign == "&" ? "and" :
                   sign == "|" ? "or" : sign == "^" ? "xor" : "";
    if (!c && !reverse && !fetch.empty()) {
        String builtin = post || dst.empty() ? "__atomic_fetch_" + fetch : "__atomic_" + fetch + "_fetch";
        if (!dst.empty()) {
            copy(dst);
            emit("=");
        }
        if (sign == "+" || sign == "-") {
            emit(String("__ftl_omp_atomic_delta<") + (sign == "-" ? "true," : "false,")
                 + (post || dst.empty() ? "true>" : "false>") + "(__ftl_ap,__ftl_arg," + mo + "," + fm + "); }");
        } else emit(builtin + "(__ftl_ap,__ftl_arg," + mo + "); }");
        return;
    }
    if (c) emit("__ftl_at __ftl_old, __ftl_new; __atomic_load(__ftl_ap,&__ftl_old," + fm + "); do {");
    else emit("__ftl_at __ftl_old = __atomic_load_n(__ftl_ap," + fm + "), __ftl_new; do {");
    String binary = reverse ? "__ftl_arg " + sign + " __ftl_old" : "__ftl_old " + sign + " __ftl_arg";
    if (compare) emit("if (!(" + binary + ")) { __ftl_new = __ftl_old; break; } __ftl_new = __ftl_arg;");
    else emit("__ftl_new = " + binary + ";");
    emit(c ? "} while (!__atomic_compare_exchange(__ftl_ap, &__ftl_old, &__ftl_new, 0,"
           : "} while (!__atomic_compare_exchange_n(__ftl_ap, &__ftl_old, __ftl_new, false,");
    emit(mo + "," + fm + "));");
    if (!dst.empty()) {
        copy(dst);
        emit(post ? "= __ftl_old;" : "= __ftl_new;");
    }
    emit("}");
}
