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
extern "C" void GOMP_critical_start();
extern "C" void GOMP_critical_end();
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
        bool critical = in_team && word("critical");
        if (!in_team && !word("parallel")) fatal(loc, "unsupported OpenMP directive (expected parallel or parallel for)");
        if (!in_team || single || critical) ++i;
        bool loop = word("for");
        if (in_team && loop == (single || critical)) fatal(loc, "expected OpenMP for, single, critical or barrier in parallel block");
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
        bool inclusive = false, strided = false;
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
            String stride = second ? "__ftl_inner_step" : "__ftl_step";
            String count = second ? "__ftl_cols" : collapse ? "__ftl_rows" : "__ftl_n";
            emit("using " + type + " = ");
            out.insert(out.end(), in.begin() + type_at, in.begin() + i);
            emit("; static_assert(std::is_integral_v<" + type + "> && sizeof(" + type + ") <= 8, \"expected integral OpenMP index\");");
            var = take(Tok::Ident);
            if (second && var.sym == index.sym) fatal(loc, "expected distinct OpenMP collapse(2) indices");
            // Copy complete expressions, evaluating them before creating the
            // team. Operators weaker than '<' cannot be part of its ungrouped
            // right operand. Both dimensions must be loop-invariant.
            auto bound = [&](Tok stop, bool upper_bound) {
                usize start = i;
                int parens = 0, brackets = 0;
                bool cast_type = false;
                while (parens || brackets || kind() != stop) {
                    Tok t = kind();
                    if (t == Tok::Eof || t == Tok::Semi || t == Tok::LBrace || t == Tok::RBrace || marker(i, begin)
                        || t == Tok::PlusPlus || t == Tok::MinusMinus || t == Tok::Assign
                        || (t >= Tok::PlusEq && t <= Tok::ShrEq) || word("throw") || word("return") || word("goto"))
                        fatal(loc, "invalid OpenMP loop bound or increment");
                    if (t == Tok::Ident && (in[i].sym == var.sym || (second && in[i].sym == index.sym)))
                        fatal(loc, "expected loop-invariant rectangular OpenMP bounds");
                    if (upper_bound && !parens && !brackets && (t == Tok::Lt || t == Tok::Gt)) {
                        if (t == Tok::Lt && !cast_type && i > start && marker(i - 1, S_static_cast)) cast_type = true;
                        else if (t == Tok::Gt && cast_type) cast_type = false;
                        else fatal(loc, "expected canonical OpenMP loop condition");
                    }
                    if (!parens && !brackets && (t == Tok::Comma || (upper_bound &&
                        (t == Tok::AmpAmp || t == Tok::PipePipe || t == Tok::EqEq || t == Tok::Ne
                         || t == Tok::Question || t == Tok::Amp || t == Tok::Pipe || t == Tok::Caret
                         || t == Tok::Le || t == Tok::Ge))))
                        fatal(loc, "expected canonical OpenMP loop condition");
                    parens += t == Tok::LParen ? 1 : t == Tok::RParen ? -1 : 0;
                    brackets += t == Tok::LBrack ? 1 : t == Tok::RBrack ? -1 : 0;
                    if (parens < 0 || brackets < 0) fatal(loc, "unbalanced OpenMP loop expression");
                    ++i;
                }
                if (i == start || cast_type) fatal(loc, "expected an OpenMP loop expression");
                return Vec<Token>(in.begin() + start, in.begin() + i);
            };
            take(Tok::Assign);
            Vec<Token> lo = bound(Tok::Semi, false);
            take(Tok::Semi);
            if (take(Tok::Ident).sym != var.sym) fatal(loc, "expected the OpenMP loop index");
            bool closed = kind() == Tok::Le;
            if (!second) inclusive = closed;
            take(closed ? Tok::Le : Tok::Lt);
            Vec<Token> hi = bound(Tok::Semi, true);
            take(Tok::Semi);
            bool prefix = kind() == Tok::PlusPlus;
            if (prefix) ++i;
            if (take(Tok::Ident).sym != var.sym) fatal(loc, "expected the OpenMP loop index");
            Vec<Token> step;
            if (!prefix && kind() == Tok::PlusEq) {
                ++i;
                step = bound(Tok::RParen, false);
                if ((step.size() == 1 && step[0].kind == Tok::IntLit && step[0].ival == 0)
                    || (step.size() == 2 && step[0].kind == Tok::Minus && step[1].kind == Tok::IntLit))
                    fatal(loc, "expected a positive OpenMP step");
                strided = true;
            } else if (!prefix) take(Tok::PlusPlus);
            take(Tok::RParen);
            emit("const " + type + " " + lower + "{");
            out.insert(out.end(), lo.begin(), lo.end());
            emit("}; const " + type + " " + upper + "{");
            out.insert(out.end(), hi.begin(), hi.end());
            emit("};");
            if (!step.empty()) {
                emit("const auto " + stride + " = (");
                out.insert(out.end(), step.begin(), step.end());
                emit("); static_assert(std::is_integral_v<decltype(" + stride + ")> && sizeof(" + stride
                     + ") <= 8, \"expected integral OpenMP step\");");
                emit("if (" + stride + " <= 0) __builtin_trap();");
            } else if (collapse) emit("const unsigned long long " + stride + " = 1;");
            String distance = "((unsigned long long)" + upper + " - (unsigned long long)" + lower + ")";
            emit("const unsigned long long " + count + " = " + upper);
            emit(closed ? ">=" : ">");
            emit(lower + " ? " + distance);
            if (!step.empty()) {
                emit("/ " + stride);
                if (!closed) emit("+ (" + distance + " % " + stride + " != 0)");
            }
            emit(closed ? "+ 1 : 0;" : ": 0;");
            if (closed) emit("if (" + upper + " >= " + lower + " && !" + count + ") __builtin_trap();");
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
        } else if (critical) {
            emit("GOMP_critical_start();");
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
                emit("= (__ftl_index)(__ftl_lo + (__ftl_i / __ftl_cols) * __ftl_step); __ftl_inner");
                out.push_back(inner);
                emit("= (__ftl_inner)(__ftl_inner_lo + (__ftl_i % __ftl_cols) * __ftl_inner_step);");
            } else if (!cyclic && !inclusive && !strided) {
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
                emit(strided ? "= (__ftl_index)(__ftl_lo + __ftl_i * __ftl_step);" : "= (__ftl_index)(__ftl_lo + __ftl_i);");
            }
        }
        auto at = [&](usize p) { return p < in.size() ? in[p].kind : Tok::Eof; };
        // Find the end of a whole statement, including any dangling else.
        // Never split on semicolons inside a loop header or a lambda.
        auto group_end = [&](usize p) {
            Tok open = at(p);
            Tok close = open == Tok::LBrace ? Tok::RBrace : open == Tok::LParen ? Tok::RParen : Tok::RBrack;
            int depth = 1;
            while (depth) {
                Tok t = at(++p);
                if (t == Tok::Eof) fatal(loc, "unterminated OpenMP statement");
                depth += t == open ? 1 : t == close ? -1 : 0;
            }
            return p + 1;
        };
        auto statement_end = [&](auto&& skip, usize p, int nesting) -> usize {
            if (nesting > 256) fatal(loc, "excessive nesting in OpenMP statement");
            Tok k = at(p);
            if (k == Tok::LBrace) return group_end(p);
            if (k == Tok::KwFor || k == Tok::KwIf || k == Tok::KwWhile || k == Tok::KwSwitch) {
                ++p;
                if (k == Tok::KwIf && at(p) == Tok::KwConstexpr) ++p;
                if (at(p) != Tok::LParen) fatal(loc, "expected parenthesized OpenMP statement header");
                p = skip(skip, group_end(p), nesting + 1);
                if (k == Tok::KwIf && at(p) == Tok::KwElse) p = skip(skip, p + 1, nesting + 1);
                return p;
            }
            if (k == Tok::KwDo) {
                p = skip(skip, p + 1, nesting + 1);
                if (at(p) != Tok::KwWhile || at(p + 1) != Tok::LParen) fatal(loc, "malformed do loop in OpenMP block");
                p = group_end(p + 1);
                if (at(p) != Tok::Semi) fatal(loc, "expected semicolon after OpenMP do loop");
            }
            while (at(p) != Tok::Semi) {
                Tok t = at(p);
                if (t == Tok::RBrace || t == Tok::Eof || marker(p, begin)) fatal(loc, "expected a complete OpenMP statement");
                p = t == Tok::LBrace || t == Tok::LParen || t == Tok::LBrack ? group_end(p) : p + 1;
            }
            return p + 1;
        };
        if (!loop && kind() != Tok::LBrace) fatal(loc, "expected an OpenMP block");
        usize stop = statement_end(statement_end, i, 0);
        usize break_end = 0, continue_end = loop ? stop : 0, lambda_end = 0, caught_end = 0;
        int depth = 0;
        while (i < stop) {
            if (marker(i, begin) && ((!loop && !in_team && depth == 1)
                    || (!critical && marker(i + 1, interner().intern("critical"))))) {
                SrcLoc outer = loc;
                self(self, i, true);
                loc = outer;
                continue;
            }
            // Only an ordinary inner loop (or switch for break) may be
            // exited. The distributed loop and a critical region may not.
            if (word("for") || word("while") || word("switch") || word("do")) {
                usize after = statement_end(statement_end, i, 0);
                break_end = max(break_end, after);
                if (!word("switch")) continue_end = max(continue_end, after);
            }
            if (kind() == Tok::LBrack && i > 0 && i >= lambda_end) {
                Tok prev = at(i - 1);
                if (prev == Tok::Assign || prev == Tok::LParen || prev == Tok::Comma || prev == Tok::LBrace
                    || prev == Tok::Semi || prev == Tok::Colon || prev == Tok::Question) {
                    usize p = group_end(i);
                    if (at(p) == Tok::LParen) p = group_end(p);
                    if (marker(p, S_mutable)) ++p;
                    if (at(p) == Tok::KwNoexcept) {
                        ++p;
                        if (at(p) == Tok::LParen) p = group_end(p);
                    }
                    if (at(p) == Tok::Arrow) {
                        ++p;
                        while (p < stop && at(p) != Tok::LBrace && at(p) != Tok::Semi && at(p) != Tok::RBrace) ++p;
                    }
                    if (at(p) == Tok::LBrace) lambda_end = group_end(p);
                }
            }
            // An explicit exception must be handled by this worker. Do not
            // let it unwind across the C callback or an OpenMP region.
            if (word("try") && at(i + 1) == Tok::LBrace) {
                usize body_end = group_end(i + 1);
                for (usize p = body_end; marker(p, S_catch) && at(p + 1) == Tok::LParen;) {
                    usize block = group_end(p + 1);
                    if (at(block) != Tok::LBrace) break;
                    if (at(p + 2) == Tok::Ellipsis && block == p + 4) caught_end = max(caught_end, body_end);
                    p = group_end(block);
                }
            }
            if (word("throw") && i >= caught_end)
                fatal(in[i].loc(), "exception may escape OpenMP worker; catch it within the same region");
            if (marker(i, begin) || (word("return") && i >= lambda_end) || word("goto") || word("co_return")
                || (word("break") && i >= break_end) || (word("continue") && i >= continue_end))
                fatal(in[i].loc(), "unsupported control flow or nested directive in OpenMP block");
            depth += kind() == Tok::LBrace ? 1 : kind() == Tok::RBrace ? -1 : 0;
            out.push_back(in[i++]);
        }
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
        emit(critical ? "GOMP_critical_end(); }" : in_team ? "GOMP_barrier(); }" : "}); }");
    };
    for (usize i = base; i < in.size();) {
        if (marker(i, begin)) directive(directive, i, false);
        else out.push_back(in[i++]);
    }
    lx.tokens.swap(out);
}
