// MIT License, see LICENSE
// Included after RawLexer. Rewrite only active, macro-expanded directives.
// Leave body tokens intact so their original spellings and locations survive.
static void expand_omp(LexResult& lx, usize base) {
    const u32 begin = interner().intern("__ftl.omp.begin"), end = interner().intern("__ftl.omp.end");
    const Vec<Token>& in = lx.tokens;
    auto marker = [&](usize k, u32 s) { return k < in.size() && in[k].kind == Tok::Ident && in[k].sym == s; };
    usize first = base;
    while (first < in.size() && !marker(first, begin)) ++first;
    if (first == in.size()) return;
    Vec<Token> out(in.begin(), in.begin() + base);
    SrcLoc loc = in[first].loc();
    auto emit = [&](StringView text) {
        Vec<Token> raw;
        RawLexer rl(text, lx, raw);
        rl.line = loc.line;
        rl.run();
        for (Token t : raw) {
            if (t.kind == Tok::Eof) break;
            t.col = loc.col;
            out.push_back(t);
        }
    };
    emit(R"(
extern "C" void GOMP_parallel(void*, void*, unsigned, unsigned);
extern "C" void GOMP_atomic_start();
extern "C" void GOMP_atomic_end();
extern "C" void GOMP_barrier();
extern "C" int omp_get_num_threads();
extern "C" int omp_get_thread_num();
template<class F> static void __ftl_omp_worker(void* p) { (*static_cast<F*>(p))(); }
template<class F> static void __ftl_omp_run(unsigned n, F f) {
    GOMP_parallel((void*)&__ftl_omp_worker<F>, (void*)&f, n, 0);
}
)");
    auto directive = [&](auto&& self, usize& i, bool in_team) -> void {
        loc = in[i++].loc();
        auto kind = [&]() { return i < in.size() ? in[i].kind : Tok::Eof; };
        auto word = [&](StringView s) {
            if (kind() == Tok::Ident) return interner().name(in[i].sym) == s;
            if (kind() >= Tok::KwInt && kind() <= Tok::KwNoexcept)
                return interner().name(u32(S_kw_Int) + u32(kind()) - u32(Tok::KwInt)) == s;
            return false;
        };
        auto take = [&](Tok k) {
            if (kind() != k || marker(i, end)) fatal(loc, "unsupported OpenMP clause or loop form");
            return in[i++];
        };
        auto scalar = [&]() {
            if (kind() != Tok::Ident && kind() != Tok::IntLit) fatal(loc, "expected an integer or name in OpenMP clause or bound");
            return in[i++];
        };
        if (in_team && word("barrier")) {
            if (!marker(++i, end)) fatal(loc, "unexpected OpenMP barrier clause");
            ++i;
            emit("GOMP_barrier();");
            return;
        }
        bool single = in_team && word("single");
        if (!in_team && !word("parallel")) fatal(loc, "unsupported OpenMP directive (expected parallel or parallel for)");
        if (!in_team || single) ++i;
        bool loop = word("for");
        if (in_team && loop == single) fatal(loc, "expected OpenMP for, single or barrier in parallel block");
        if (loop) ++i;
        bool scheduled = false, cyclic = false, team = false, dynamic = false;
        bool collapse = false;
        i64 chunk = 1;
        enum Op { Add, BitOr, Maximum, Minimum };
        struct Reduction { Token var; Op op; String type, result; };
        Vec<Reduction> reductions;
        Token nt{};
        Vec<Token> condition;
        while (!marker(i, end)) {
            if (in_team && (!loop || (!word("schedule") && !word("collapse")))) fatal(loc, "unsupported OpenMP worksharing clause");
            if (word("num_threads") && !team) {
                team = true;
                ++i;
                take(Tok::LParen);
                nt = scalar();
                if (nt.kind == Tok::IntLit && nt.ival <= 0) fatal(loc, "expected positive OpenMP thread count");
            } else if (word("if") && condition.empty()) {
                ++i;
                take(Tok::LParen);
                int d = 0;
                while (d || kind() != Tok::RParen) {
                    if (kind() == Tok::Eof || marker(i, end)) fatal(loc, "unterminated OpenMP condition");
                    d += kind() == Tok::LParen ? 1 : kind() == Tok::RParen ? -1 : 0;
                    condition.push_back(in[i++]);
                }
                if (condition.empty()) fatal(loc, "empty OpenMP condition");
            } else if (loop && word("collapse") && !collapse) {
                ++i;
                take(Tok::LParen);
                if (take(Tok::IntLit).ival != 2) fatal(loc, "expected OpenMP collapse(2)");
                collapse = true;
            } else if (loop && word("schedule") && !scheduled) {
                scheduled = true;
                ++i;
                take(Tok::LParen);
                dynamic = word("dynamic");
                if (in_team && dynamic) fatal(loc, "expected static OpenMP worksharing schedule");
                if (!dynamic && !word("static")) fatal(loc, "unsupported OpenMP schedule");
                ++i;
                if (kind() == Tok::Comma) {
                    ++i;
                    chunk = take(Tok::IntLit).ival;
                    if (chunk < 1 || (!dynamic && chunk != 1)) fatal(loc, "unsupported OpenMP chunk size");
                    cyclic = !dynamic;
                }
            } else if (word("reduction")) {
                ++i;
                take(Tok::LParen);
                Op op = word("max") ? Maximum : word("min") ? Minimum : kind() == Tok::Pipe ? BitOr : Add;
                if (op == Add) take(Tok::Plus);
                else ++i;
                take(Tok::Colon);
                for (;;) {
                    Token var = take(Tok::Ident);
                    if (any_of(reductions, [&](const Reduction& r) { return r.var.sym == var.sym; }))
                        fatal(loc, "repeated OpenMP reduction variable");
                    String id = std::to_string(reductions.size());
                    reductions.push_back({var, op, "__ftl_red_type" + id, "__ftl_result" + id});
                    if (kind() != Tok::Comma) break;
                    ++i;
                }
            } else fatal(loc, "unsupported or repeated OpenMP clause");
            take(Tok::RParen);
        }
        ++i;
        emit("{");
        // Separate counters from each other and from captures, independent
        // of stack alignment. Bound scratch space, never the team size.
        if (dynamic) emit(R"(
enum { __ftl_slots = 32 };
unsigned long long __ftl_queue[8 * (__ftl_slots + 1) + 1];
for (int __ftl_s = 1; __ftl_s <= __ftl_slots; ++__ftl_s)
    __ftl_queue[8 * __ftl_s] = 0;
)");
        for (const auto& r : reductions) {
            emit("using " + r.type + " = decltype(");
            out.push_back(r.var);
            emit("); auto* " + r.result + " = &");
            out.push_back(r.var);
            emit(";");
        }
        Token index{}, inner{};
        bool inclusive = false;
        auto dimension = [&](Token& var, bool second) {
            if (!word("for")) fatal(loc, "expected canonical OpenMP for loop");
            ++i;
            take(Tok::LParen);
            usize type_at = i;
            if (kind() == Tok::Ident) {
                ++i;
                while (kind() == Tok::ColonColon) {
                    ++i;
                    take(Tok::Ident);
                }
            } else take(Tok::KwInt);
            String type = second ? "__ftl_inner" : "__ftl_index";
            String lower = second ? "__ftl_inner_lo" : "__ftl_lo";
            String upper = second ? "__ftl_inner_hi" : "__ftl_hi";
            String count = second ? "__ftl_cols" : collapse ? "__ftl_rows" : "__ftl_n";
            emit("using " + type + " = ");
            out.insert(out.end(), in.begin() + type_at, in.begin() + i);
            emit("; static_assert(std::is_integral_v<" + type + "> && sizeof(" + type + ") <= 8, \"expected integral OpenMP index\");");
            var = take(Tok::Ident);
            take(Tok::Assign);
            Token lo = scalar();
            take(Tok::Semi);
            if (take(Tok::Ident).sym != var.sym) fatal(loc, "expected the OpenMP loop index");
            bool closed = kind() == Tok::Le;
            if (!second) inclusive = closed;
            take(closed ? Tok::Le : Tok::Lt);
            Vec<Token> hi{scalar()};
            if (second && (var.sym == index.sym || (lo.kind == Tok::Ident && lo.sym == index.sym)
                           || (hi[0].kind == Tok::Ident && hi[0].sym == index.sym)))
                fatal(loc, "expected rectangular OpenMP collapse(2) with distinct indices");
            while (kind() == Tok::Dot || kind() == Tok::Arrow) {
                hi.push_back(in[i++]);
                hi.push_back(take(Tok::Ident));
                if (kind() == Tok::LParen) {
                    hi.push_back(in[i++]);
                    hi.push_back(take(Tok::RParen));
                }
            }
            take(Tok::Semi);
            bool prefix = kind() == Tok::PlusPlus;
            if (prefix) ++i;
            if (take(Tok::Ident).sym != var.sym) fatal(loc, "expected the OpenMP loop index");
            if (!prefix) take(Tok::PlusPlus);
            take(Tok::RParen);
            emit("const " + type + " " + lower + "{");
            out.push_back(lo);
            emit("}; const " + type + " " + upper + "{");
            out.insert(out.end(), hi.begin(), hi.end());
            emit("}; const unsigned long long " + count + " = " + upper);
            emit(closed ? ">=" : ">");
            emit(lower + " ? (unsigned long long)" + upper + " - (unsigned long long)" + lower);
            emit(closed ? "+ 1 : 0;" : ": 0;");
        };
        if (loop) dimension(index, false);
        if (collapse) {
            dimension(inner, true);
            emit("if (__ftl_cols && __ftl_rows > ~0ULL / __ftl_cols) __builtin_trap();");
            emit("const unsigned long long __ftl_n = __ftl_rows * __ftl_cols;");
        }
        if (!in_team) {
            emit("__ftl_omp_run(");
            if (!condition.empty()) {
                emit("(");
                out.insert(out.end(), condition.begin(), condition.end());
                emit(") ?");
            }
            if (team) out.push_back(nt);
            else emit("0");
            if (!condition.empty()) emit(": 1");
            if (collapse) emit(", [&, __ftl_lo, __ftl_inner_lo, __ftl_cols, __ftl_n]() {");
            else if (loop) emit(", [&, __ftl_lo, __ftl_n]() {");
            else emit(", [&]() {");
        } else if (single) {
            // A single region may choose any team member. All members
            // encounter the implicit barrier emitted after the block.
            emit("if (omp_get_thread_num() == 0)");
        }
        for (const auto& r : reductions) {
            emit(r.type);
            out.push_back(r.var);
            if (r.op == Maximum) emit("= std::numeric_limits<" + r.type + ">::lowest();");
            else if (r.op == Minimum) emit("= std::numeric_limits<" + r.type + ">::max();");
            else emit("{};");
        }
        if (loop) {
            emit("unsigned long long __ftl_tid = omp_get_thread_num(), __ftl_nt = omp_get_num_threads();");
            if (dynamic) {
                // Plain dynamic allows nonmonotonic assignment. Split chunk
                // numbers into disjoint ranges. Each worker starts locally,
                // then steals one chunk at a time until every range is empty.
                // Avoid a quadratic scan for short loops or oversized teams.
                // A serialized team owns every chunk in order and can run
                // the original contiguous loop without claiming tickets.
                // Only ticket uniqueness needs synchronization. At most one
                // failed fetch-add per worker per range can overshoot its
                // limit. If even that could wrap, use a saturating CAS.
                emit("const unsigned long long __ftl_chunk = " + std::to_string(chunk) + ";");
                emit(R"(
const unsigned long long __ftl_count = __ftl_n / __ftl_chunk + (__ftl_n % __ftl_chunk != 0);
const unsigned long long __ftl_parts = __ftl_nt <= __ftl_slots && __ftl_count >= __ftl_nt * __ftl_nt ? __ftl_nt : 1;
const unsigned long long __ftl_width = __ftl_count / __ftl_parts, __ftl_extra = __ftl_count % __ftl_parts;
unsigned long long __ftl_owner = __ftl_parts == 1 ? 0 : __ftl_tid;
for (unsigned long long __ftl_pass = 0; __ftl_pass < __ftl_parts; ++__ftl_pass) {
unsigned long long* __ftl_counter = &__ftl_queue[8 * (__ftl_owner + 1)];
const unsigned long long __ftl_base = __ftl_owner * __ftl_width + (__ftl_owner < __ftl_extra ? __ftl_owner : __ftl_extra);
const unsigned long long __ftl_limit = __ftl_width + (__ftl_owner < __ftl_extra);
for (;;) {
    unsigned long long __ftl_b = 0, __ftl_e = __ftl_n;
    if (__ftl_nt != 1) {
    unsigned long long __ftl_ticket;
    if (__ftl_limit <= ~0ULL - 0xffffffffULL) {
        __ftl_ticket = __atomic_fetch_add(__ftl_counter, 1ULL, 0);
    } else {
        do {
            __ftl_ticket = __atomic_load_n(__ftl_counter, 0);
        } while (__ftl_ticket < __ftl_limit &&
                 !__atomic_compare_exchange_n(__ftl_counter, &__ftl_ticket, __ftl_ticket + 1, false, 0, 0));
    }
    if (__ftl_ticket >= __ftl_limit) break;
    __ftl_ticket += __ftl_base;
    __ftl_b = __ftl_ticket * __ftl_chunk;
    __ftl_e = __ftl_n - __ftl_b > __ftl_chunk ? __ftl_b + __ftl_chunk : __ftl_n;
    }
)");
            } else if (cyclic) {
                emit(R"(
for (unsigned long long __ftl_i = __ftl_tid; __ftl_i < __ftl_n;
     __ftl_i = __ftl_n - __ftl_i > __ftl_nt ? __ftl_i + __ftl_nt : __ftl_n) {
)");
            } else {
                emit(R"(
unsigned long long __ftl_q = __ftl_n / __ftl_nt, __ftl_r = __ftl_n % __ftl_nt;
unsigned long long __ftl_b = __ftl_tid * __ftl_q + (__ftl_tid < __ftl_r ? __ftl_tid : __ftl_r);
unsigned long long __ftl_e = __ftl_b + __ftl_q + (__ftl_tid < __ftl_r);
)");
            }
            if (collapse) {
                // Schedule the row-major iteration space. Empty dimensions
                // yield no tickets, so no division by zero is evaluated.
                if (!cyclic) emit("for (unsigned long long __ftl_i = __ftl_b; __ftl_i < __ftl_e; ++__ftl_i) {");
                emit("__ftl_index");
                out.push_back(index);
                emit("= (__ftl_index)(__ftl_lo + __ftl_i / __ftl_cols); __ftl_inner");
                out.push_back(inner);
                emit("= (__ftl_inner)(__ftl_inner_lo + __ftl_i % __ftl_cols);");
            } else if (!cyclic && !inclusive) {
                // Exclusive contiguous bounds fit the declared index. Keep
                // the induction in that type so SIMD sees a unit stride.
                emit("const __ftl_index __ftl_stop = (__ftl_index)(__ftl_lo + __ftl_e);");
                emit("for (__ftl_index");
                out.push_back(index);
                emit("= (__ftl_index)(__ftl_lo + __ftl_b);");
                out.push_back(index);
                emit("< __ftl_stop; ++");
                out.push_back(index);
                emit(") {");
            } else {
                if (!cyclic) emit("for (unsigned long long __ftl_i = __ftl_b; __ftl_i < __ftl_e; ++__ftl_i) {");
                emit("__ftl_index");
                out.push_back(index);
                emit("= (__ftl_index)(__ftl_lo + __ftl_i);");
            }
        }
        // A nested ordinary for is a single statement. Consume its entire
        // header before looking for the semicolon or block ending its body.
        bool nested_for = false;
        while (loop && word("for")) {
            nested_for = true;
            out.push_back(in[i++]);
            out.push_back(take(Tok::LParen));
            int parens = 1;
            while (parens) {
                if (kind() == Tok::Eof || marker(i, begin) || kind() == Tok::LBrace || kind() == Tok::RBrace
                    || word("return") || word("goto") || word("throw") || word("co_return"))
                    fatal(loc, "unsupported nested loop header in OpenMP block");
                parens += kind() == Tok::LParen ? 1 : kind() == Tok::RParen ? -1 : 0;
                out.push_back(in[i++]);
            }
        }
        bool braced = kind() == Tok::LBrace;
        if (!braced && (!loop || (kind() != Tok::Ident && kind() != Tok::PlusPlus && kind() != Tok::MinusMinus)))
            fatal(loc, "expected an OpenMP block or simple loop body");
        int depth = 0, break_depth = nested_for && braced ? 1 : 0;
        usize nested_body = in.size();
        do {
            if (marker(i, begin) && !loop && !in_team && depth == 1) {
                SrcLoc outer = loc;
                self(self, i, true);
                loc = outer;
                continue;
            }
            // A break may leave an ordinary nested loop, but never the
            // distributed loop. Only recognize braced bodies with a complete
            // parenthesized header, not arbitrary blocks inside an if.
            if (braced && !break_depth && (word("for") || word("while") || word("switch"))
                && i + 1 < in.size() && in[i + 1].kind == Tok::LParen) {
                int parens = 1;
                usize k = i + 2;
                while (parens && k < in.size()) {
                    parens += in[k].kind == Tok::LParen ? 1 : in[k].kind == Tok::RParen ? -1 : 0;
                    ++k;
                }
                if (k < in.size() && in[k].kind == Tok::LBrace) nested_body = k;
            }
            if (i == nested_body) break_depth = depth + 1;
            if (kind() == Tok::Eof || marker(i, begin) || word("return") || word("goto") || (word("break") && !break_depth)
                || word("throw") || word("co_return"))
                fatal(loc, "unsupported control flow or nested directive in OpenMP block");
            if (!braced && (kind() == Tok::LBrace || kind() == Tok::RBrace)) fatal(loc, "expected a simple OpenMP loop body");
            depth += kind() == Tok::LBrace ? 1 : kind() == Tok::RBrace ? -1 : 0;
            if (depth < break_depth) break_depth = 0;
            out.push_back(in[i++]);
        } while (braced ? depth != 0 : out.back().kind != Tok::Semi);
        if (loop) emit("}");
        if (dynamic) emit("if (__ftl_nt == 1) break; } if (++__ftl_owner == __ftl_parts) __ftl_owner = 0; }");
        if (!reductions.empty()) {
            emit("GOMP_atomic_start();");
            for (const auto& r : reductions) {
                if (r.op == Maximum || r.op == Minimum) {
                    emit("if (");
                    out.push_back(r.var);
                    emit((r.op == Maximum ? "> *" : "< *") + r.result + ") *" + r.result + " =");
                } else emit("*" + r.result + (r.op == Add ? " +=" : " |="));
                out.push_back(r.var);
                emit(";");
            }
            emit("GOMP_atomic_end();");
        }
        emit(in_team ? "GOMP_barrier(); }" : "}); }");
    };
    for (usize i = base; i < in.size();) {
        if (marker(i, begin)) directive(directive, i, false);
        else out.push_back(in[i++]);
    }
    lx.tokens.swap(out);
}
