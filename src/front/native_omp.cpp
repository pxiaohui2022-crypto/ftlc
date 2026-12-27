// MIT License, see LICENSE
// Included after RawLexer. Rewrite only active, macro-expanded directives.
// Leave body tokens intact so their original spellings and locations survive.
#include "front/native_omp_c.h"
#include "front/native_omp_loop.h"
#include "front/native_omp_simd.h"
#include "front/native_omp_task.cpp"
#include "front/native_omp_atomic.h"
#include "front/native_omp_target.h"
#include "front/native_omp_reduction.h"

template<class Emit> static void omp_prelude(Emit& emit, bool c, bool full) {
    if (c) omp_c_runtime(emit);
    else emit(R"(
extern "C" void GOMP_parallel(void*, void*, unsigned, unsigned) noexcept;
extern "C" void GOMP_atomic_start() noexcept;
extern "C" void GOMP_atomic_end() noexcept;
extern "C" void GOMP_critical_start() noexcept;
extern "C" void GOMP_critical_end() noexcept;
extern "C" void GOMP_critical_name_start(void**) noexcept;
extern "C" void GOMP_critical_name_end(void**) noexcept;
extern "C" void GOMP_ordered_start() noexcept;
extern "C" void GOMP_ordered_end() noexcept;
extern "C" void GOMP_barrier() noexcept;
extern "C" bool GOMP_barrier_cancel() noexcept;
extern "C" bool GOMP_cancel(int, bool) noexcept;
extern "C" bool GOMP_cancellation_point(int) noexcept;
extern "C" bool GOMP_single_start() noexcept;
extern "C" void* GOMP_single_copy_start() noexcept;
extern "C" void GOMP_single_copy_end(void*) noexcept;
extern "C" unsigned GOMP_sections_start(unsigned) noexcept;
extern "C" unsigned GOMP_sections_next() noexcept;
extern "C" void GOMP_sections_end_nowait() noexcept;
extern "C" int omp_get_num_threads();
extern "C" int omp_get_thread_num();
template<class F> static void __ftl_omp_worker(void* p) { (*static_cast<F*>(p))(); }
template<class F> static void __ftl_omp_worker_copy(void* p) { F f = *static_cast<F*>(p); f(); }
template<class F> static void __ftl_omp_run(unsigned n, unsigned flags, F f) {
    GOMP_parallel((void*)&__ftl_omp_worker<F>, (void*)&f, n, flags);
}
template<class F> static void __ftl_omp_run_copy(unsigned n, unsigned flags, const F& f) {
    GOMP_parallel((void*)&__ftl_omp_worker_copy<F>, (void*)&f, n, flags);
}
template<class T> static T* __ftl_omp_address(T& x) noexcept {
    return (T*)&const_cast<char&>(reinterpret_cast<const volatile char&>(x));
}
template<class T> static void __ftl_omp_assign(T& dst, const T& src) {
    if constexpr (std::is_array_v<T>) {
        for (unsigned long k=0; k<sizeof(T)/sizeof(dst[0]); ++k) __ftl_omp_assign(dst[k],src[k]);
    } else dst = src;
}
)");
    if (!c) omp_loop_runtime(emit);
    if (!c) omp_reduction_runtime(emit);
    if (!c && full) {
        emit(omp_task_prelude);
        emit(omp_atomic_prelude);
        emit(omp_target_runtime);
    }
}

// Module directives must precede user declarations. Emit the runtime once
// after collecting the complete graph, including imported inline bodies.
void module_omp_prelude(LexResult& lx, SrcLoc loc) {
    auto emit = [&](StringView text) { lex_code(text, loc, lx, lx.tokens); };
    for (u32 sym : lx.module_locks) {
        emit("void* _;");
        lx.tokens[lx.tokens.size()-2].sym = sym;
    }
    omp_prelude(emit, false, lx.module_omp == 2);
}

static void expand_omp(LexResult& lx, usize base) {
    const u32 begin = interner().intern("__ftl.omp.begin"), end = interner().intern("__ftl.omp.end");
    const Vec<Token>& in = lx.tokens;
    auto marker = [&](usize k, u32 s) { return k < in.size() && in[k].kind == Tok::Ident && in[k].sym == s; };
    usize first = base;
    while (first < in.size() && !marker(first, begin)) ++first;
    if (first == in.size()) return;
    if (lex_options.native_omp) omp_task_split(lx.tokens, first, begin, end);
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
    // Emit a distinct, process-wide lock for each critical name. Symbols
    // contain a dot so a user's ordinary C++ names can never alias them.
    auto lock_name = [&](Token t) {
        t.sym = interner().intern(".gomp_critical_user_" + String(interner().name(t.sym)));
        t.spelling = 0;
        return t;
    };
    UnorderedSet<u32> locks;
    for (usize k = first; k + 3 < in.size(); ++k)
        if (marker(k, begin) && marker(k+1, interner().intern("critical"))
            && in[k+2].kind == Tok::LParen && in[k+3].kind == Tok::Ident && locks.insert(in[k+3].sym).second) {
            if (lx.import_header) {
                lx.module_locks.push_back(lock_name(in[k+3]).sym);
                continue;
            }
            emit("void*");
            out.push_back(lock_name(in[k+3]));
            emit(";");
        }
    const bool c = !lex_options.cxx;
    if (!c && lx.import_header) lx.module_omp = lex_options.native_omp ? 2 : 1;
    else omp_prelude(emit, c, lex_options.native_omp);
    OmpReductions<decltype(emit)> reductions{in,out,end,emit,{}};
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
        if (marker(p, begin)) {
            usize q = p+1;
            while (!marker(q, end)) {
                if (at(q) == Tok::Eof) fatal(loc, "unterminated OpenMP directive");
                ++q;
            }
            if (marker(p+1, interner().intern("barrier")) || marker(p+1, interner().intern("flush"))
                || marker(p+1, interner().intern("cancel")) || marker(p+1, interner().intern("cancellation"))
                || marker(p+1, interner().intern("taskwait")) || marker(p+1, interner().intern("taskyield")))
                return q+1;
            return skip(skip, q+1, nesting+1);
        }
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
    enum Region { Outside, Parallel, Workshare, Sections, Single, Masked, OrderedLoop, Ordered, Critical, Task, Group,
                  Simd, Target, Teams };
    struct Context {
        Region region = Outside;
        usize depth = 0;
        String* leave = nullptr;
        String* team_exit = nullptr;
        bool nowait = false;
    };
    // Cancellation exits are ordinary branches within one outlined
    // function. The C++ goto machinery runs lexical cleanups. Workshare
    // labels precede the libgomp end call and its implicit barrier.
    usize exit_id = 0;
    auto target = [&](String& label) -> const String& {
        if (label.empty()) label = "__ftl_omp_exit" + std::to_string(exit_id++);
        return label;
    };
    bool cancellable = false;
    u32 cancel = interner().intern("cancel"), point = interner().intern("cancellation");
    for (usize k = first; k < in.size(); ++k)
        if (marker(k, begin) && (marker(k+1, cancel) || marker(k+1, point))
            && marker(k + (marker(k+1, cancel) ? 2 : 3), interner().intern("parallel"))) {
            cancellable = true;
            break;
        }
    auto directive = [&](auto&& self, usize& i, Context parent) -> void {
        if (parent.depth > 128) fatal(loc, "excessive nesting of OpenMP regions");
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
        auto accept = [&](StringView s) {
            if (!word(s)) return false;
            ++i;
            return true;
        };
        auto finish = [&]() {
            if (!marker(i, end)) fatal(loc, "unexpected OpenMP clause");
            ++i;
        };
        auto copy = [&](const Vec<Token>& source) { out.insert(out.end(),source.begin(),source.end()); };
        auto expression = [&]() {
            take(Tok::LParen);
            usize p = group_end(i-1)-1;
            if (i == p) fatal(loc, "empty OpenMP clause");
            Vec<Token> value(in.begin()+i, in.begin()+p);
            i = p+1;
            return value;
        };
        if (accept("threadprivate")) {
            take(Tok::LParen);
            for (;;) {
                usize start = i;
                if (!c && kind() == Tok::ColonColon) ++i;
                Token id = take(Tok::Ident);
                while (!c && kind() == Tok::ColonColon) {
                    ++i;
                    id = take(Tok::Ident);
                }
                lx.omp_threadprivate_names.insert(id.sym);
                Token mark = id;
                mark.sym = interner().intern("__ftl.omp.threadprivate");
                out.push_back(mark);
                out.insert(out.end(), in.begin() + start, in.begin() + i);
                emit(";");
                if (kind() != Tok::Comma) break;
                ++i;
            }
            take(Tok::RParen);
            finish();
            return;
        }
        String leave, worker_exit;
        String* team_exit = parent.team_exit;
        bool nowait = false;
        auto barrier = [&]() {
            if (cancellable && team_exit) emit("{ if (GOMP_barrier_cancel()) goto " + target(*team_exit) + "; }");
            else emit("GOMP_barrier();");
        };
        auto body = [&](usize& i, bool loop, Region region, usize boundary = 0) {
            Context context{region, parent.depth+1, region == Parallel ? team_exit : &leave,
                            region == Task ? nullptr : team_exit, nowait};
            if (!boundary && marker(i, begin)) {
                SrcLoc outer = loc;
                self(self, i, context);
                loc = outer;
                return;
            }
            usize stop = boundary ? boundary : statement_end(statement_end, i, 0);
            usize break_end = 0, continue_end = loop ? stop : 0, lambda_end = 0, caught_end = 0;
            while (i < stop) {
                if (marker(i, begin)) {
                    SrcLoc outer = loc;
                    self(self, i, context);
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
                out.push_back(in[i++]);
            }
        };
        if (!c && accept("declare")) {
            if (!accept("reduction")) fatal(loc, "unsupported OpenMP declaration");
            reductions.declare(i,loc);
            return;
        }
        if (word("cancel") || word("cancellation")) {
            bool request = accept("cancel");
            if (!request) {
                ++i;
                if (!accept("point")) fatal(loc, "expected OpenMP cancellation point");
            }
            unsigned which = accept("parallel") ? 1 : accept("for") ? 2 : accept("sections") ? 4
                             : accept("taskgroup") ? 8 : 0;
            if (!which || !parent.leave || parent.region != (which == 1 ? Parallel : which == 2 ? Workshare
                    : which == 4 ? Sections : Task))
                fatal(loc, "OpenMP cancellation must be closely nested in its matching region");
            if (parent.nowait) fatal(loc, "OpenMP cancellation in nowait worksharing region");
            emit(request ? "{ if (GOMP_cancel(" : "{ if (GOMP_cancellation_point(");
            emit(std::to_string(which));
            if (request) {
                if (accept("if")) {
                    Vec<Token> test = expression();
                    if (test.size() >= 2 && test[0].kind == Tok::Ident && test[0].sym == cancel && test[1].kind == Tok::Colon)
                        test.erase(test.begin(), test.begin()+2);
                    if (test.empty()) fatal(loc, "empty OpenMP cancel condition");
                    emit(", (");
                    copy(test);
                    emit(")");
                } else emit(", 1");
            }
            finish();
            emit(")) goto " + target(*parent.leave) + "; }");
            return;
        }
        bool group = word("taskgroup");
        bool task_simd = word("taskloop") && marker(i+1, interner().intern("simd"));
        auto task_body = [&](usize& p, bool loop) { body(p, loop, group ? Group : task_simd ? Simd : Task); };
        if (omp_task_directive(in, i, begin, end, loc, out, emit, task_body, leave)) return;
        bool restricted = parent.region != Outside && parent.region != Parallel;
        if (accept("atomic")) {
            omp_atomic(in, i, end, loc, out, emit, group_end, statement_end);
            return;
        }
        if (accept("barrier")) {
            if (restricted) fatal(loc, "invalid closely nested OpenMP barrier");
            finish();
            barrier();
            return;
        }
        if (accept("flush")) {
            bool ordered = accept("acquire") || accept("release") || accept("acq_rel") || accept("seq_cst");
            if (!ordered && kind() == Tok::LParen) {
                ++i;
                emit("{");
                for (;;) {
                    emit("(void)sizeof(");
                    out.push_back(take(Tok::Ident));
                    emit(");");
                    if (kind() != Tok::Comma) break;
                    ++i;
                }
                take(Tok::RParen);
                emit("}");
            }
            finish();
            emit("__builtin_ftl_asm(6);");
            return;
        }
        if (word("critical") || word("ordered")) {
            bool ordered = accept("ordered");
            if (!ordered) ++i;
            if (ordered && parent.region != Outside && parent.region != OrderedLoop)
                fatal(loc, "OpenMP ordered region requires an enclosing ordered loop");
            Token lock{};
            if (!ordered && kind() == Tok::LParen) {
                ++i;
                lock = lock_name(take(Tok::Ident));
                take(Tok::RParen);
            }
            if (!ordered && accept("hint")) {
                Vec<Token> hint = expression();
                emit(c ? "_Static_assert((" : "static_assert((");
                copy(hint);
                emit(lock.kind == Tok::Ident ? ") >= 0, \"invalid OpenMP hint\");"
                                             : ") == 0, \"nonzero OpenMP hint requires a name\");");
            }
            finish();
            auto guard = [&](String side) {
                if (ordered) emit("GOMP_ordered_" + side + "();");
                else if (lock.kind == Tok::Ident) {
                    emit("GOMP_critical_name_" + side + "(&");
                    out.push_back(lock);
                    emit(");");
                } else emit("GOMP_critical_" + side + "();");
            };
            emit("{");
            guard("start");
            body(i, false, ordered ? Ordered : Critical);
            guard("end");
            emit("}");
            return;
        }
        OmpTargetPlan<decltype(emit)> device{in,out,i,loc,end,emit};
        device.parse(parent.region == Target);
        bool target_region = device.mode == decltype(device)::Region;
        bool parallel = accept("parallel");
        if (parallel) team_exit = &worker_exit;
        bool workloop = accept("for");
        bool simd = accept("simd");
        bool loop = workloop || simd || device.distribute;
        bool sections = !loop && accept("sections");
        bool single = !parallel && !loop && !sections && accept("single");
        bool master = !parallel && !loop && !sections && !single && accept("master");
        bool masked = !parallel && !loop && !sections && !single && !master && accept("masked");
        if (!parallel && !loop && !sections && !single && !master && !masked && !device.teams && !device.mode)
            fatal(loc, "unsupported OpenMP directive");
        if ((device.teams && parallel && !device.distribute) || (device.distribute && parallel && !workloop)
            || (device.distribute && workloop && !parallel) || (device.mode > decltype(device)::Region
            && (parallel || loop || sections || single || master || masked)))
            fatal(loc, "invalid OpenMP target or teams combination");
        if (!parallel && restricted && (workloop || sections || single || masked || master))
            fatal(loc, "invalid closely nested OpenMP work-sharing region");
        OmpLoopPlan<decltype(emit)> plan{in, out, i, loc, begin, end, emit};
        plan.serial = !workloop;
        plan.distributed = device.distribute;
        enum Attr : unsigned { Private=1, First=2, Last=4, Shared=8, Reduce=16, Broadcast=32, Copyin=64, Linear=128 };
        struct Item {
            Token var;
            unsigned attr;
            String type, outside, op;
            OmpRedItem red;
            bool needs_pointer() const { return attr & (First|Last|Reduce|Copyin); }
        };
        Vec<Item> items;
        Vec<Token> team, condition, filter;
        bool has_reduction = false, inscan = false;
        usize broadcasts = 0;
        String sharing;
        unsigned bind = 0;
        auto attribute = [&](Token var, unsigned attr, const String& op) {
            for (auto& v : items) if (v.var.sym == var.sym) {
                if ((v.attr | attr) == (First|Last) && !(v.attr & attr)) {
                    v.attr |= attr;
                    return;
                }
                fatal(var.loc(), "conflicting OpenMP data-sharing clauses");
            }
            String id = std::to_string(items.size());
            items.push_back({var, attr, "__ftl_omp_type" + id, "__ftl_omp_out" + id, op, {}});
        };
        OmpSimdClauses<decltype(emit)> lanes{plan};
        while (!marker(i, end)) {
            if (device.clause(parallel, condition)) {
                if (kind() == Tok::Comma && marker(++i, end)) fatal(loc, "trailing comma on OpenMP directive");
                continue;
            }
            if (loop && plan.clause()) continue;
            if (parallel && team.empty() && accept("num_threads")) {
                team = expression();
                if ((team.size() == 1 && team[0].kind == Tok::IntLit && team[0].ival <= 0)
                    || (team.size() == 2 && team[0].kind == Tok::Minus && team[1].kind == Tok::IntLit))
                    fatal(loc, "expected positive OpenMP thread count");
            } else if ((parallel || simd) && accept("if")) {
                lanes.parse_if(expression(), parallel, simd, condition);
            } else if (parallel && !bind && accept("proc_bind")) {
                take(Tok::LParen);
                bind = accept("primary") || accept("master") ? 2 : accept("close") ? 3 : accept("spread") ? 4 : 0;
                if (!bind) fatal(loc, "invalid OpenMP proc_bind policy");
                take(Tok::RParen);
            } else if (masked && filter.empty() && accept("filter")) {
                filter = expression();
            } else if (!parallel && !nowait && (workloop || single || sections) && accept("nowait")) {
                nowait = true;
            } else if (parallel && sharing.empty() && accept("default")) {
                take(Tok::LParen);
                if (!word("none") && !word("shared") && !word("private") && !word("firstprivate"))
                    fatal(loc, "unknown OpenMP default data-sharing attribute");
                sharing = String(interner().name(in[i++].sym));
                take(Tok::RParen);
            } else if (loop && accept("order")) {
                lanes.order();
            } else if (simd && lanes.length.empty() && accept("simdlen")) {
                lanes.length = expression();
            } else if (simd && lanes.safe.empty() && accept("safelen")) {
                lanes.safe = expression();
            } else if (simd && accept("aligned")) {
                lanes.hint(true);
            } else if (simd && accept("nontemporal")) {
                lanes.hint(false);
            } else if (simd && accept("linear")) {
                take(Tok::LParen);
                Vec<Token> vars;
                for (;;) {
                    vars.push_back(take(Tok::Ident));
                    if (kind() != Tok::Comma) break;
                    ++i;
                }
                String step = lanes.linear_step();
                for (Token v : vars) attribute(v, Linear|Last, step);
                plan.lastprivate = true;
            } else {
                unsigned attr = 0;
                if (!masked && !master && accept("private")) attr = Private;
                else if ((parallel || workloop || single || sections || target_region || device.teams || device.distribute)
                         && accept("firstprivate")) attr = First;
                else if ((loop || sections) && accept("lastprivate")) attr = Last, plan.lastprivate = true;
                else if ((parallel || device.teams) && accept("shared")) attr = Shared;
                else if (parallel && accept("copyin")) attr = Copyin;
                else if (single && accept("copyprivate")) attr = Broadcast;
                else if ((parallel || loop || sections || device.teams) && accept("reduction")) attr = Reduce;
                else fatal(loc, "unsupported or repeated OpenMP clause");
                take(Tok::LParen);
                String op;
                if (attr == Reduce) {
                    bool scan = !c && at(i+1)==Tok::Comma && accept("inscan");
                    if (scan || (!c && at(i+1)==Tok::Comma && accept("default"))) take(Tok::Comma);
                    if (has_reduction && scan != inscan) fatal(loc, "cannot mix inscan and ordinary OpenMP reductions");
                    has_reduction = true;
                    inscan = scan;
                    if (!c) op = reductions.identifier(i,loc);
                    else if (word("max") || word("min")) op = String(interner().name(in[i].sym));
                    else switch (kind()) {
                        case Tok::Plus: case Tok::Minus: op = "+"; break;
                        case Tok::Star: op = "*"; break;
                        case Tok::Pipe: op = "|"; break;
                        case Tok::Amp: op = "&"; break;
                        case Tok::Caret: op = "^"; break;
                        case Tok::AmpAmp: op = "&&"; break;
                        case Tok::PipePipe: op = "||"; break;
                        default: fatal(loc, "invalid OpenMP reduction identifier");
                    }
                    if (c) ++i;
                    take(Tok::Colon);
                }
                for (;;) {
                    attribute(take(Tok::Ident), attr, op);
                    if (!c && attr == Reduce) {
                        auto& r = items.back().red;
                        r.id = std::to_string(items.size()-1);
                        if (kind() == Tok::LBrack) reductions.section(r,i,loc);
                    }
                    broadcasts += attr == Broadcast;
                    if (kind() != Tok::Comma) break;
                    ++i;
                }
                take(Tok::RParen);
            }
            if (kind() == Tok::Comma && marker(++i, end)) fatal(loc, "trailing comma on OpenMP directive");
        }
        ++i;
        if (inscan && (!loop || (parallel && !workloop) || plan.scheduled || plan.ordered))
            fatal(loc, "OpenMP inscan requires an unordered loop without a schedule clause");
        if (nowait && broadcasts) fatal(loc, "OpenMP copyprivate and nowait are incompatible");
        if (!workloop && (plan.scheduled || plan.ordered)) fatal(loc, "invalid standalone OpenMP SIMD clause");
        emit("{");
        if (target_region) {
            for (const auto& v : items) if (v.attr & (Last|Reduce)) {
                if (none_of(device.maps, [&](const auto& m) { return m.object[0].sym == v.var.sym; }))
                    device.maps.push_back({{v.var},{},{},3});
            }
        }
        if (device.begin()) { emit("}"); return; }
        lanes.apply_order();
        if (simd) lanes.declare();
        // A combined parallel loop evaluates its bounds and chunk in
        // the parallel data environment. Taskloops keep encounter-time
        // evaluation and capture the resulting iteration space.
        const bool worker_bounds = parallel && workloop && !device.distribute;
        if (worker_bounds) plan.read_dimensions();
        else if (loop) plan.declare();
        device.partition();
        // SIMD iteration variables declared outside the loop are implicitly
        // linear (or lastprivate for collapse), unless explicitly private.
        if (simd) for (const auto& d : plan.dims) {
            if (!d.decl.empty() || any_of(items, [&](const Item& v) { return v.var.sym == d.var.sym; })) continue;
            attribute(d.var, Last, "");
            plan.lastprivate = true;
        }
        bool barrier_before = false;
        for (auto& v : items) {
            if (plan.index(v.var.sym) && v.attr != Private && v.attr != Last && !(v.attr & Linear))
                fatal(v.var.loc(), "invalid OpenMP iteration variable clause");
            if (plan.index(v.var.sym) && v.attr == Private) continue;
            if (lex_options.native_omp) {
                Token check = v.var;
                check.sym = interner().intern(v.attr == Shared ? "__ftl.omp.referenced"
                    : v.attr == Copyin ? "__ftl.omp.copyin" : v.attr == Broadcast
                    ? "__ftl.omp.copyprivate" : !parallel && (workloop || sections || single)
                    && (v.attr & (First | Last)) ? "__ftl.omp.workshared" : "__ftl.omp.item");
                out.push_back(check);
                out.push_back(v.var);
                emit(";");
            }
            if (v.attr == Shared) continue;
            if (v.red.section) {
                reductions.bind(v,i,barrier_before);
                continue;
            }
            emit(c ? "typedef __typeof__(" : "using " + v.type + " = std::remove_reference_t<decltype(");
            out.push_back(v.var);
            emit(c ? ") " + v.type + ";" : ")>;");
            if (v.needs_pointer()) {
                emit((c ? v.type : String("auto")) + "* " + v.outside + (c ? " = &" : " = __ftl_omp_address("));
                out.push_back(v.var);
                emit(c ? ";" : ");");
            }
            if ((v.attr & Linear) && !plan.index(v.var.sym)) {
                if (c) emit(omp_c_integral("*" + v.outside, true));
                else emit("static_assert(std::is_integral_v<" + v.type + "> || std::is_pointer_v<" + v.type
                          + ">, \"expected pointer or integer in OpenMP linear clause\");");
                emit((c ? "__auto_type " : "const auto ") + v.outside + "_base = *" + v.outside + ";");
            }
            if (!c && v.attr == Reduce) reductions.bind(v,i,barrier_before);
        }
        if (parallel) {
            bool by_val = sharing == "firstprivate";
            if (c) {
                omp_c_marker(out, loc, by_val ? "__ftl.omp.c.first" : "__ftl.omp.c.run");
                emit("(");
            } else emit(by_val ? "__ftl_omp_run_copy(" : "__ftl_omp_run(");
            if (!condition.empty()) {
                emit("(");
                copy(condition);
                emit(") ?");
            }
            if (team.empty()) emit("0");
            else {
                emit("(");
                copy(team);
                emit(")");
            }
            if (!condition.empty()) emit(": 1");
            emit(", " + std::to_string(bind) + ", [");
            bool explicit_only = sharing == "none";
            if (!explicit_only) emit(by_val ? "=," : "&,");
            emit(sharing == "private" ? "__ftl_omp_parallel_private_marker" : "__ftl_omp_parallel_marker");
            for (const auto& v : items) {
                if (v.attr == Shared && (explicit_only || by_val || sharing == "private")) {
                    emit(", &");
                    out.push_back(v.var);
                } else if ((explicit_only || sharing == "private") && v.needs_pointer()) emit(", " + v.outside);
                if ((explicit_only || sharing == "private") && v.red.section) emit(", "+v.red.lo()+", "+v.red.count());
            }
            if (!by_val) {
                if (loop && !worker_bounds) plan.capture();
                for (usize k = 0; k < lanes.steps.size(); ++k) emit(", " + lanes.step_name(k));
                for (const auto& v : items)
                    if ((v.attr & Linear) && !plan.index(v.var.sym)) emit(", " + v.outside + "_base");
            }
            emit(c ? "] {" : by_val ? "]() mutable {" : "]() {");
            if (cancellable) emit("{");
        } else if (single) {
            // The selected thread publishes this table to its peers. It
            // must remain live until the barrier after their assignments.
            if (broadcasts) emit("void* __ftl_copy[" + std::to_string(broadcasts)
                + "]; void** __ftl_from = (void**)GOMP_single_copy_start(); if (!__ftl_from) {");
            else emit("if (GOMP_single_start()) {");
        } else if (master || masked) {
            emit("if (omp_get_thread_num() == (");
            if (!filter.empty()) copy(filter);
            else emit("0");
            emit(")) {");
        } else emit("{");
        auto copy_item = [&](const Item& v, const String& source, bool write_back = false) {
            if (c) omp_c_marker(out, loc, "__ftl.omp.c.copy");
            emit(c ? "(" : "__ftl_omp_assign(");
            if (write_back) emit(source + ",");
            out.push_back(v.var);
            if (!write_back) emit("," + source);
            emit(");");
        };
        for (const auto& v : items) {
            if (v.attr == Shared || v.attr == Broadcast || plan.index(v.var.sym)) continue;
            if (v.attr & Linear) {
                // Snapshot all initial values before a worksharing thread can
                // publish the last logical iteration into the same storage.
                if (!parallel && workloop) barrier_before = true;
                continue;
            }
            if (v.attr == Copyin) {
                emit("if (omp_get_thread_num())");
                copy_item(v, "*" + v.outside);
                barrier_before = true;
                continue;
            }
            if (!c && v.attr == Reduce) { if (!inscan) reductions.init(v); continue; }
            emit(v.type);
            out.push_back(v.var);
            if (v.attr & First) {
                if (c) {
                    emit(";");
                    copy_item(v, "*" + v.outside);
                } else {
                    emit("=");
                    Token init = v.var;
                    init.sym = interner().intern("__ftl.omp.first");
                    out.push_back(init);
                    emit("*" + v.outside + ";");
                }
                if (v.attr & Last) barrier_before = true;
            } else if (v.attr == Reduce) {
                if (v.op == "max" || v.op == "min") emit(omp_c_limit(v.type, v.op == "max"));
                else if (v.op == "&") emit("= ~(" + v.type + ")0;");
                else if (v.op == "*" || v.op == "&&") emit("= 1;");
                else emit("= 0;");
            } else emit(";");
        }
        if (worker_bounds) plan.emit_bounds();
        if (barrier_before && (parallel || workloop || sections)) barrier();
        auto last = [&]() {
            for (const auto& v : items) if (v.attr & Last) {
                if (plan.index(v.var.sym)) emit("*" + v.outside + " = " + plan.after_index(v.var.sym) + ";");
                else copy_item(v, "*" + v.outside, true);
            }
        };
        if (sections) {
            take(Tok::LBrace);
            usize count = 0;
            for (usize p = i; at(p) != Tok::RBrace;) {
                if (marker(p, begin) && marker(p+1,interner().intern("section"))) {
                    if (!marker(p+2, end)) fatal(loc, "unexpected OpenMP section clause");
                    p += 3;
                } else if (count) fatal(loc, "expected OpenMP section directive");
                ++count;
                p = statement_end(statement_end, p, 0);
            }
            emit("for (unsigned __ftl_part=GOMP_sections_start(" + std::to_string(count) +
                 "); __ftl_part; __ftl_part=GOMP_sections_next()) switch (__ftl_part) {");
            for (usize n = 1; n <= count; ++n) {
                if (marker(i, begin) && marker(i+1,interner().intern("section"))) i += 3;
                emit("case " + std::to_string(n) + ": {");
                body(i, false, Sections);
                if (n == count) last();
                emit("break; }");
            }
            take(Tok::RBrace);
            emit("}");
            if (!leave.empty()) emit(leave + ":;");
            emit("GOMP_sections_end_nowait();");
        } else if (inscan) {
            if (kind()!=Tok::LBrace) fatal(loc,"expected a compound OpenMP scan loop body");
            reductions.scan(i, group_end(i), plan, items, [&](usize pos, usize stop) {
                body(pos, false, workloop ? Workshare : Simd, stop);
                if (pos != stop) fatal(loc, "OpenMP scan must separate structured blocks");
            }, last);
        } else if (loop) {
            if (simd) lanes.worker_condition();
            usize before = out.size();
            plan.open();
            // Bind the reduction list to the generated iteration loop, not
            // to its enclosing schedule, the worker or a nested user loop.
            if (simd && has_reduction && lanes.enabled()) {
                Vec<Token> marks;
                for (const auto& v : items) if (v.attr == Reduce && v.op == "+" && !v.red.custom && !v.red.section) lanes.sum(marks, v.var);
                usize at = out.size();
                while (at > before && out[at-1].kind != Tok::KwFor) --at;
                if (at > before && !marks.empty()) out.insert(out.begin()+at, marks.begin(), marks.end());
            }
            // Use the global ordinal, including the schedule's chunk offset.
            // Compute the offset modulo 2^64 before converting to signed for
            // negative pointer steps, avoiding signed multiplication overflow.
            for (const auto& v : items) if ((v.attr & Linear) && !plan.index(v.var.sym)) {
                emit(v.type);
                out.push_back(v.var);
                emit(" = (" + v.type + ")(" + v.outside + "_base + (long long)(__ftl_i * (__ftl_omp_u64)"
                     + v.op + "));");
            }
            // A continue on the logical last iteration must still copy out.
            if (plan.lastprivate) emit("do {");
            body(i, true, plan.ordered ? OrderedLoop : simd ? Simd : Workshare);
            if (plan.lastprivate) {
                emit(plan.distributed ? "} while (0); if (__ftl_i == __ftl_total-1) {"
                                      : "} while (0); if (__ftl_i == __ftl_n-1) {");
                last();
                emit("}");
            }
            plan.close(leave);
            if (simd && !workloop && plan.dims.size() == 1) {
                const auto& d = plan.dims.front();
                if (d.decl.empty()) for (const auto& v : items) if (v.var.sym == d.var.sym && (v.attr & Last))
                    emit("if (!__ftl_n) *" + v.outside + " = " + d.lo + ";");
            }
        } else body(i, false, parallel ? Parallel : single ? Single : device.teams ? Teams :
                         target_region ? Target : device.mode ? parent.region : Masked);
        if (has_reduction && !inscan) {
            bool sync = parallel || workloop || sections;
            if (sync) emit("GOMP_atomic_start();");
            for (const auto& v : items) if (v.attr == Reduce) {
                if (!c) {
                    reductions.combine(v);
                    continue;
                }
                if (v.op == "max" || v.op == "min") {
                    emit("if (");
                    out.push_back(v.var);
                    emit((v.op == "max" ? "> *" : "< *") + v.outside + ") *" + v.outside + " =");
                } else if (v.op == "&&" || v.op == "||")
                    emit("*" + v.outside + " = *" + v.outside + " " + v.op);
                else emit("*" + v.outside + " " + v.op + "=");
                out.push_back(v.var);
                emit(";");
            }
            if (sync) emit("GOMP_atomic_end();");
        }
        if (broadcasts) {
            usize slot = 0;
            for (const auto& v : items) if (v.attr == Broadcast) {
                emit("__ftl_copy[" + std::to_string(slot++) + "] = (void*)" + (c ? "&" : "__ftl_omp_address("));
                out.push_back(v.var);
                emit(c ? ";" : ");");
            }
            emit("GOMP_single_copy_end(__ftl_copy); } else {");
            usize n = 0;
            for (const auto& v : items) if (v.attr == Broadcast) {
                copy_item(v, "*(" + v.type + "*)__ftl_from[" + std::to_string(n++) + "]");
            }
        }
        if (parallel) {
            if (cancellable) emit("}");
            if (!worker_exit.empty()) emit(worker_exit + ":;");
            emit("});");
        } else {
            emit("}");
            if (!nowait && (workloop || sections || single)) barrier();
            if (nowait && workloop && barrier_before && cancellable && team_exit)
                emit("if (GOMP_cancellation_point(1)) goto " + target(*team_exit) + ";");
        }
        device.close();
        emit("}");
    };
    for (usize i = base; i < in.size();) {
        if (marker(i, begin)) directive(directive, i, Context{});
        else out.push_back(in[i++]);
    }
    lx.tokens.swap(out);
}
