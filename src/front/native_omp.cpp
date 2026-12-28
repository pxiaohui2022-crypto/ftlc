// MIT License, see LICENSE
// Included after RawLexer. Rewrite only active, macro-expanded directives.
// Leave body tokens intact so their original spellings and locations survive.
#include "front/native_omp_c.h"
#include "front/native_omp_team.h"
#include "front/native_omp_directive_name.h"
#include "front/native_omp_loop.h"
#include "front/native_omp_doacross.h"
#include "front/native_omp_simd.h"
#include "front/native_omp_induction.h"
#include "front/native_omp_allocate.h"
#include "front/native_omp_reduction.h"
#include "front/native_omp_task_reduction.h"
#include "front/native_omp_task.cpp"
#include "front/native_omp_context.h"
#include "front/native_omp_select.h"
#include "front/native_omp_meta.h"
#include "front/native_omp_atomic.h"
#include "front/native_omp_target.h"
#include "front/native_omp_interop.h"
#include "front/native_omp_workred.h"
#include "front/native_omp_conditional.h"
#include "front/native_omp_group.h"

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
extern "C" void GOMP_warning(const char*,unsigned long) noexcept;
extern "C" void GOMP_error(const char*,unsigned long) noexcept;
extern "C" bool GOMP_barrier_cancel() noexcept;
extern "C" bool GOMP_cancel(int, bool) noexcept;
extern "C" bool GOMP_cancellation_point(int) noexcept;
extern "C" bool GOMP_single_start() noexcept;
extern "C" void* GOMP_single_copy_start() noexcept;
extern "C" void GOMP_single_copy_end(void*) noexcept;
extern "C" unsigned GOMP_sections_start(unsigned) noexcept;
extern "C" unsigned GOMP_sections2_start(unsigned,unsigned long*,void**) noexcept;
extern "C" void GOMP_scope_start(unsigned long*) noexcept;
extern "C" void GOMP_workshare_task_reduction_unregister(bool) noexcept;
extern "C" unsigned GOMP_parallel_reductions(void*,void*,unsigned,unsigned) noexcept;
extern "C" bool GOMP_loop_start(long,long,long,long,long,long*,long*,unsigned long*,void**) noexcept;
extern "C" bool GOMP_loop_ull_start(bool,unsigned long long,unsigned long long,unsigned long long,long,unsigned long long,
                                   unsigned long long*,unsigned long long*,unsigned long*,void**) noexcept;
extern "C" bool GOMP_loop_ull_ordered_start(bool,unsigned long long,unsigned long long,unsigned long long,long,unsigned long long,
                                           unsigned long long*,unsigned long long*,unsigned long*,void**) noexcept;
extern "C" unsigned GOMP_sections_next() noexcept;
extern "C" void GOMP_sections_end_nowait() noexcept;
extern "C" int omp_get_num_threads() noexcept;
extern "C" int omp_get_thread_num() noexcept;
template<class F> static void __ftl_omp_worker(void* p) { (*static_cast<F*>(p))(); }
template<class F> static void __ftl_omp_worker_copy(void* p) { F f = *static_cast<F*>(p); f(); }
template<class F> static void __ftl_omp_run(unsigned n, unsigned flags, F f) {
    GOMP_parallel((void*)&__ftl_omp_worker<F>, (void*)&f, n, flags);
}
template<class F> static void __ftl_omp_run_copy(unsigned n, unsigned flags, const F& f) {
    GOMP_parallel((void*)&__ftl_omp_worker_copy<F>, (void*)&f, n, flags);
}
template<bool Copy,class F> static void __ftl_omp_red_worker(void* p) {
    F* f = (F*)((void**)p)[1];
    if constexpr (Copy) { F local = *f; local(); }
    else (*f)();
}
template<bool Copy,class F> static unsigned __ftl_omp_run_red(unsigned n, unsigned flags, unsigned long* group, F f) {
    void* packet[] = { group, &f };
    return GOMP_parallel_reductions((void*)&__ftl_omp_red_worker<Copy,F>, packet, n, flags);
}
template<class F> static void __ftl_omp_team_scope(F f) { f(); }
template<class F> static void __ftl_omp_team_scope_copy(const F& f) { F copy=f; copy(); }
template<class T> static T* __ftl_omp_address(T& x) noexcept {
    return (T*)&const_cast<char&>(reinterpret_cast<const volatile char&>(x));
}
template<class T> static void __ftl_omp_assign(T& dst, const T& src) {
    if constexpr (std::is_array_v<T>) {
        for (unsigned long k=0; k<sizeof(T)/sizeof(dst[0]); ++k) __ftl_omp_assign(dst[k],src[k]);
    } else dst = src;
}
)");
    if (full) {
        if (c) emit(R"(
extern int omp_get_default_device(void) __attribute__((__nothrow__));
extern int omp_get_initial_device(void) __attribute__((__nothrow__));
extern void omp_set_default_device(int) __attribute__((__nothrow__));
extern void GOMP_interop(int,int,void**,const int*,const char**,int,void**,int,void**,unsigned,void**) __attribute__((__nothrow__));
)");
        else emit(R"(
extern "C" int omp_get_default_device() noexcept;
extern "C" void omp_set_num_threads(int) noexcept;
extern "C" int omp_get_initial_device() noexcept;
extern "C" void omp_set_default_device(int) noexcept;
extern "C" void GOMP_interop(int,int,void**,const int*,const char**,int,void**,int,void**,unsigned,void**) noexcept;
struct __ftl_omp_dispatch_device {
    int saved;
    explicit __ftl_omp_dispatch_device(int d) noexcept : saved(omp_get_default_device()) { omp_set_default_device(d); }
    ~__ftl_omp_dispatch_device() noexcept { omp_set_default_device(saved); }
};
)");
        emit("static int __ftl_omp_initial_device(int d) { return d == -1 || d == omp_get_initial_device(); }");
    }
    if (!c) omp_loop_runtime(emit);
    if (full) {
        omp_doacross_runtime(emit, c);
        emit(omp_task_reduction_runtime);
        emit(omp_task_vla_runtime);
        if (c) emit(omp_c_task_vla_runtime);
    }
    if (!c) omp_reduction_runtime(emit);
    omp_induction_runtime(emit,c);
    if (!c && full) {
        emit(omp_task_prelude);
        emit(omp_alloc_task_runtime);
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
    SrcLoc loc = in[first].loc();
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
            if (omp_across_at(in, p, begin) || marker(p+1, interner().intern("error"))
                || marker(p+1, interner().intern("barrier")) || marker(p+1, interner().intern("flush"))
                || marker(p+1, interner().intern("cancel")) || marker(p+1, interner().intern("cancellation"))
                || marker(p+1, interner().intern("depobj")) || marker(p+1, interner().intern("interop"))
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
    omp_select_directives(lx, first, begin, end, group_end, statement_end);
    if (lex_options.native_omp) omp_task_split(lx.tokens, first, begin, end);
    Vec<Token> out(in.begin(), in.begin() + base);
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
    UnorderedSet<u32> locks, active_locks;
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
    Vec<OmpInductionDecl> induction_decls;
    if (c) reductions.c_runtime();
    bool groups=false;
    const u32 group_id=interner().intern("groupprivate");
    for (usize k=first;k<in.size();++k) if (marker(k,begin) && marker(k+1,group_id)) {
        if (lx.import_header) fatal(in[k].loc(),"OpenMP groupprivate in a module is not supported");
        groups=true;
        omp_group_runtime(emit,c);
        break;
    }
    OmpTaskReduction<decltype(emit)> task_ops(reductions);
    enum Region { Outside, Parallel, Workshare, Sections, Single, Masked, OrderedLoop, Ordered, Critical, Task, Group,
                  Simd, Target, Teams, Concurrent, Scope, ReverseTarget };
    struct Context {
        Region region = Outside;
        usize depth = 0;
        String* leave = nullptr;
        String* team_exit = nullptr;
        bool nowait = false;
        OmpDoacross<decltype(emit)>* across = nullptr;
        bool block_collective = false, block_masked = false;
        Vec<String> widths;
    };
    // Cancellation exits are ordinary branches within one outlined
    // function. The C++ goto machinery runs lexical cleanups. Workshare
    // labels precede the libgomp end call and its implicit barrier.
    usize exit_id = 0;
    usize count_id = 0;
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
    OmpRequirements requirements;
    Vec<SrcLoc> target_regions, variant_regions, assumption_regions;
    const u32 variant_id = interner().intern("variant"), declare_id = interner().intern("declare");
    bool variants = lx.import_header;
    for (usize k=first; !variants && k<in.size(); ++k)
        variants = marker(k,begin) && (marker(k+1,interner().intern("dispatch"))
            || marker(k+2,variant_id) || marker(k+3,variant_id));
    Vec<OmpTargetPlan<decltype(emit)>::Mapper> mappers;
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
        if (parent.region == ReverseTarget)
            fatal(loc, "OpenMP construct in a reverse-offload target region");
        if (parent.region == Concurrent && !word("parallel") && !word("loop") && !word("simd")
            && !word("unroll") && !word("tile") && !word("fuse") && !word("reverse") && !word("interchange"))
            fatal(loc, "invalid OpenMP construct inside an order(concurrent) region");
        if (parent.region == Simd && !word("tile") && !word("unroll") && !word("fuse")
            && !word("reverse") && !word("interchange") && !word("simd") && !word("loop") && !word("atomic") && !word("ordered"))
            fatal(loc, "invalid OpenMP construct inside a simd region");
        auto copy = [&](const Vec<Token>& source) { out.insert(out.end(),source.begin(),source.end()); };
        auto expression = [&]() {
            take(Tok::LParen);
            usize p = group_end(i-1)-1;
            if (i == p) fatal(loc, "empty OpenMP clause");
            Vec<Token> value(in.begin()+i, in.begin()+p);
            i = p+1;
            return value;
        };
        auto annotation = [&](StringView name) {
            Token mark = in[i-1];
            mark.kind = Tok::Ident;
            mark.sym = interner().intern(name);
            mark.spelling = 0;
            out.push_back(mark);
        };
        if (accept("nothing")) { finish(); return; }
        if (accept("error")) {
            bool where = false, severity = false, runtime = false, warn = false;
            Vec<Token> message;
            while (!marker(i,end)) {
                if (!where && accept("at")) {
                    where = true;
                    take(Tok::LParen);
                    runtime = accept("execution");
                    if (!runtime && !accept("compilation")) fatal(loc, "invalid OpenMP error at clause");
                    take(Tok::RParen);
                } else if (!severity && accept("severity")) {
                    severity = true;
                    take(Tok::LParen);
                    warn = accept("warning");
                    if (!warn && !accept("fatal")) fatal(loc, "invalid OpenMP error severity");
                    take(Tok::RParen);
                } else if (message.empty() && accept("message")) message = expression();
                else fatal(loc,"invalid OpenMP error clause");
                if (kind() == Tok::Comma && marker(++i,end)) fatal(loc,"missing OpenMP error clause");
            }
            finish();
            if (runtime) {
                emit(warn ? "GOMP_warning(" : "GOMP_error(");
                if (message.empty()) emit("0");
                else { emit("("); copy(message); emit(")"); }
                emit(", ~0UL);");
            } else {
                String diagnostic = "OpenMP error directive";
                if (!message.empty()) {
                    diagnostic += ": ";
                    for (const auto& t : message) {
                        if (t.kind != Tok::StrLit) fatal(loc, "expected a literal OpenMP compilation message");
                        diagnostic += lx.strings[t.str];
                    }
                }
                if (!warn) fatal(loc, "{}", diagnostic);
                warning(Warn::Cpp, loc, "{}", diagnostic);
            }
            return;
        }
        if (accept("requires")) {
            annotation("__ftl.omp.requires");
            requirements.parse(in, i, end, loc);
            return;
        }
#include "front/native_omp_variant.h"
        auto assumptions = [&](StringView name) {
            annotation(name);
            while (!marker(i,end)) {
                if (kind()==Tok::Eof) fatal(loc,"unterminated OpenMP assumption");
                out.push_back(in[i++]);
            }
            annotation("__ftl.omp.assumes.done");
            finish();
        };
        if (word("assumes") || ((word("begin") || word("end")) && marker(i+1,interner().intern("assumes")))) {
            bool closed = accept("end");
            bool open = !closed && accept("begin");
            ++i;
            if (closed) {
                if (assumption_regions.empty()) fatal(loc,"unmatched OpenMP end assumes");
                assumption_regions.pop_back();
                annotation("__ftl.omp.assumes.end");
                finish();
                return;
            }
            if (open) assumption_regions.push_back(loc);
            assumptions(open ? "__ftl.omp.assumes.begin" : "__ftl.omp.assumes");
            return;
        }
        if (accept("interop")) {
            requirements.device_seen = true;
            OmpInteropPlan<decltype(emit)> plan{lx,in,out,i,loc,end,emit};
            plan.lower();
            finish();
            return;
        }
        if (word("target")) requirements.device_seen = true;
        bool associated = accept("__ftl.omp.decl");
        if (associated || word("begin") || word("end") || (word("declare") && marker(i+1, interner().intern("target")))) {
            bool close = accept("end");
            bool open = !close && accept("begin");
            if (associated && (close || open)) fatal(loc,"delimited OpenMP directive in a decl attribute");
            if (!accept("declare") || !accept("target")) fatal(loc, "expected OpenMP declare target");
            if (close) {
                if (target_regions.empty()) fatal(loc, "unmatched OpenMP end declare target");
                target_regions.pop_back();
                annotation("__ftl.omp.target.end");
                finish();
                return;
            }
            requirements.device_seen = true;
            // An unpaired declare target may apply to one procedure. A
            // paired directive without 'begin' is the legacy region form.
            if (!open && !associated && marker(i,end)) {
                usize nested = 0;
                for (usize p = i+1; p+3 < in.size(); ++p) if (marker(p,begin)) {
                    if (marker(p+1,interner().intern("begin")) && marker(p+2,declare_id)
                        && marker(p+3,interner().intern("target"))) ++nested;
                    if (marker(p+1,interner().intern("end")) && marker(p+2,declare_id)
                        && marker(p+3,interner().intern("target"))) {
                        if (!nested) { open = true; break; }
                        --nested;
                    }
                }
            }
            if (open) target_regions.push_back(loc);
            if (kind()==Tok::Comma && marker(++i,end)) fatal(loc,"missing OpenMP declare target clause");
            annotation(associated ? "__ftl.omp.target.associated" : open ? "__ftl.omp.target.begin"
                : marker(i,end) ? "__ftl.omp.target.function" : "__ftl.omp.target.list");
            // Keep list items intact for qualified lookup and storage checks.
            while (!marker(i, end)) {
                if (kind() == Tok::Eof) fatal(loc, "unterminated OpenMP declare target");
                out.push_back(in[i++]);
            }
            annotation("__ftl.omp.target.done");
            finish();
            return;
        }
        bool group_var=accept("groupprivate");
        if (group_var || accept("threadprivate")) {
            Vec<usize> markers;
            take(Tok::LParen);
            for (;;) {
                usize start = i;
                if (!c && kind() == Tok::ColonColon) ++i;
                Token id = take(Tok::Ident);
                while (!c && kind() == Tok::ColonColon) {
                    ++i;
                    id = take(Tok::Ident);
                }
                if (!group_var) lx.omp_threadprivate_names.insert(id.sym);
                Token mark = id;
                mark.sym = interner().intern(group_var ? "__ftl.omp.groupprivate" : "__ftl.omp.threadprivate");
                if (group_var) markers.push_back(out.size());
                out.push_back(mark);
                out.insert(out.end(), in.begin() + start, in.begin() + i);
                emit(";");
                if (kind() != Tok::Comma) break;
                ++i;
            }
            take(Tok::RParen);
            if (group_var && accept("device_type")) {
                take(Tok::LParen);
                if (accept("nohost")) {
                    for (usize p:markers) out[p].sym=interner().intern("__ftl.omp.groupprivate.nohost");
                } else if (!accept("host") && !accept("any")) fatal(loc,"invalid OpenMP groupprivate device_type");
                take(Tok::RParen);
            }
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
        OmpDoacross<decltype(emit)>* ordered_plan = nullptr;
        String traits;
        Vec<String> widths = parent.widths;
        auto body = [&](usize& i, bool loop, Region region, usize boundary = 0) {
            if (!traits.empty()) omp_c_marker(out,loc,"__ftl.omp.context." + traits);
            Context context{region, parent.depth+1, region == Parallel ? team_exit : &leave,
                            region == Task || region == Target ? nullptr : team_exit, nowait, ordered_plan};
            if (region != Target) context.widths = widths;
            // Neither a taskgroup nor a scope changes the encountering
            // team. Keep outer nesting restrictions through either one.
            if (region != Parallel && region != Target) {
                bool transparent = region == Group || region == Scope;
                context.block_collective = parent.block_collective || !transparent;
                context.block_masked = parent.block_masked || (!transparent && region != Masked && region != Critical);
            }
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
                if ((region == Concurrent || region == ReverseTarget) && kind() == Tok::Ident && at(i+1) == Tok::LParen
                    && interner().name(in[i].sym).starts_with("omp_")
                    && at(i-1) != Tok::Dot && at(i-1) != Tok::Arrow)
                    fatal(in[i].loc(), "OpenMP runtime call in {} region",
                          region == Concurrent ? "an order(concurrent)" : "a reverse-offload target");
                if (word("throw") && i >= caught_end)
                    fatal(in[i].loc(), "exception may escape OpenMP worker; catch it within the same region");
                if (marker(i, begin) || (word("return") && i >= lambda_end) || word("goto") || word("co_return")
                    || (word("break") && i >= break_end) || (word("continue") && i >= continue_end))
                    fatal(in[i].loc(), "unsupported control flow or nested directive in OpenMP block");
                out.push_back(in[i++]);
            }
        };
        if (accept("assume")) {
            assumptions("__ftl.omp.assume");
            if (kind()!=Tok::LBrace) fatal(loc,"expected a structured block after OpenMP assume");
            if (parent.depth) body(i,false,parent.region);
            return;
        }
        OmpAllocatePlan<decltype(emit)> allocation{in,out,i,loc,end,emit};
        if (accept("allocate")) {
            if (!lex_options.native_omp) fatal(loc, "OpenMP allocate requires -fopenmp");
            allocation.directive();
            return;
        }
        if (accept("fuse")) {
            OmpLoopPlan<decltype(emit)> plan{in,out,i,loc,begin,end,emit};
            plan.fuse(statement_end, [&]() { body(i,true,parent.region); });
            return;
        }
        if (word("unroll") || word("tile") || word("reverse") || word("interchange")) {
            OmpLoopPlan<decltype(emit)> transform{in,out,i,loc,begin,end,emit};
            transform.serial = transform.transform_only = true;
            emit("{");
            transform.declare();
            transform.open();
            body(i, true, parent.region);
            transform.close();
            emit("}");
            return;
        }
        if (word("declare_induction") || (word("declare") && marker(i+1,interner().intern("induction")))) {
            i += word("declare") ? 2 : 1;
            omp_declare_induction(reductions,induction_decls,i,loc);
            return;
        }
        if (accept("declare")) {
            if (accept("mapper")) {
                OmpTargetPlan<decltype(emit)> device{in,out,i,loc,end,emit};
                device.mappers=&mappers;
                device.declare_mapper();
                return;
            }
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
        bool group = word("taskgroup") || word("taskgraph");
        bool task_simd = word("taskloop") && marker(i+1, interner().intern("simd"));
        auto task_body = [&](usize& p, bool loop, bool concurrent) {
            body(p, loop, group ? Group : concurrent ? Concurrent : task_simd ? Simd : Task);
        };
        if (omp_task_directive(in, i, begin, end, loc, out, emit, task_body, leave, statement_end, task_ops, induction_decls)) return;
        bool restricted = parent.block_collective;
        if (accept("atomic")) {
            omp_atomic(in, i, end, loc, out, emit, group_end, statement_end, requirements);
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
            if (ordered && (word("depend") || word("doacross"))) {
                if (!parent.across) fatal(loc, "OpenMP doacross requires a closely enclosing ordered loop");
                parent.across->directive(loc);
                return;
            }
            if (ordered && parent.across) fatal(loc, "incompatible OpenMP ordered block in a doacross loop");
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
            u32 key = lock.kind == Tok::Ident ? lock.sym : 0;
            if (!ordered && !active_locks.insert(key).second)
                fatal(loc, "nested OpenMP critical regions must use distinct names");
            emit("{");
            guard("start");
            body(i, false, ordered ? Ordered : Critical);
            guard("end");
            emit("}");
            if (!ordered) active_locks.erase(key);
            return;
        }
        OmpTargetPlan<decltype(emit)> device{in,out,i,loc,end,emit};
        device.mappers=&mappers;
        device.parse(parent.region == Target);
        bool target_region = device.mode == decltype(device)::Region;
        bool parallel = accept("parallel");
        if (parallel) team_exit = &worker_exit;
        bool workloop = accept("for");
        bool simd = accept("simd");
        if (variants) {
            if (target_region) traits += 't';
            if (device.teams) traits += 'T';
            if (parallel) traits += 'p';
            if (workloop) traits += 'f';
            if (simd) traits += 's';
        }
        bool generic = !workloop && !simd && !device.distribute
            && (parallel || device.teams || !device.mode) && accept("loop");
        bool loop = workloop || simd || device.distribute || generic;
        enum class Binding { Unspecified, Thread, Parallel, Teams };
        Binding binding = Binding::Unspecified;
        bool standalone = !loop && !device.teams && !device.mode;
        bool sections = standalone && accept("sections");
        standalone &= !parallel && !sections;
        bool single = standalone && accept("single");
        bool master = standalone && !single && accept("master");
        bool masked = standalone && !single && !master && accept("masked");
        bool scope = standalone && !single && !master && !masked && accept("scope");
        using DN = OmpDirectiveNames;
        DN names{in,i,unsigned((target_region ? DN::Target : 0) | (device.teams ? DN::Teams : 0)
            | (device.distribute ? DN::Distribute : 0) | (parallel ? DN::Parallel : 0)
            | (workloop ? DN::For : 0) | (simd ? DN::Simd : 0) | (generic ? DN::Loop : 0)
            | (sections ? DN::Sections : 0) | (single ? DN::Single : 0) | (scope ? DN::Scope : 0)
            | (masked ? DN::Masked : 0))};
        auto argument=[&](unsigned allowed,unsigned* selected=nullptr) {
            take(Tok::LParen);
            usize stop=group_end(i-1)-1;
            unsigned owner=names.read(allowed);
            if (selected) *selected=owner ? owner : (names.present&allowed);
            if (i>=stop) fatal(loc,"empty OpenMP clause");
            Vec<Token> value(in.begin()+i,in.begin()+stop);
            i=stop+1;
            return value;
        };
        if (!parallel && !loop && !sections && !single && !master && !masked && !scope && !device.teams && !device.mode)
            fatal(loc, "unsupported OpenMP directive");
        if (device.teams && !device.mode && parent.region != Outside && parent.region != Target)
            fatal(loc, "OpenMP teams requires an enclosing target or an outermost region");
        if ((device.teams && parallel && !device.distribute) || (device.distribute && parallel && !workloop)
            || (device.distribute && workloop && !parallel) || (device.mode > decltype(device)::Region
            && (parallel || loop || sections || single || master || masked)))
            fatal(loc, "invalid OpenMP target or teams combination");
        if ((!parallel && restricted && (workloop || sections || single || scope))
            || (parent.block_masked && (masked || master)))
            fatal(loc, "invalid closely nested OpenMP work-sharing region");
        OmpLoopPlan<decltype(emit)> plan{in, out, i, loc, begin, end, emit};
        plan.serial = !workloop;
        plan.distributed = device.distribute;
        enum Attr : unsigned { Private=1, First=2, Last=4, Shared=8, Reduce=16, Broadcast=32, Copyin=64, Linear=128, Induct=256 };
        struct Item {
            Token var;
            unsigned attr;
            String type, outside, op;
            OmpRedItem red;
            bool task = false;
            usize conditional = 0;
            bool implicit_simd_index = false;
            unsigned layer = 0;
            bool parent_shared = false;
            bool needs_pointer() const { return attr & (First|Last|Reduce|Copyin); }
        };
        Vec<Item> items;
        OmpWorkReduction<decltype(emit), Item> task_red{emit, task_ops, items};
        OmpConditionalLast<decltype(emit), Item> conditional{emit, out, items};
        OmpTargetReduction<decltype(emit)> target_red{emit,out,loc,{in,out,i,loc,end,emit},task_ops};
        OmpTeamSize<decltype(emit)> team{in,out,i,loc,emit};
        Vec<Token> condition, filter;
        bool has_reduction = false, ordinary_reduction = false, inscan = false;
        usize broadcasts = 0;
        String sharing, team_sharing;
        unsigned bind = 0;
        // A distribution/worksharing firstprivate can read an explicitly
        // shared variable of its enclosing teams/parallel constituent.
        // Keep one snapshot and remember both claims for duplicate checks.
        auto merge_shared = [&](Item& v, unsigned attr, unsigned layer) {
            if (v.parent_shared) return false;
            bool outer_first=v.attr==Shared && attr==First;
            if (!outer_first && !(attr==Shared && (v.attr&First))) return false;
            unsigned parent_layer=outer_first ? v.layer : layer;
            unsigned child=outer_first ? layer : v.layer;
            if (!(parent_layer==DN::Teams && child==DN::Distribute) &&
                !(parent_layer==DN::Parallel && (child==DN::For || child==DN::Sections)))
                return false;
            v.layer=child;
            v.attr=outer_first ? First : v.attr;
            v.parent_shared=true;
            return true;
        };
        auto attribute = [&](Token var, unsigned attr, const String& op, unsigned layer=0) -> Item& {
            for (auto& v : items) if (v.var.sym == var.sym) {
                if (merge_shared(v,attr,layer)) return v;
                if ((v.attr | attr) == (First|Last) && !(v.attr & attr)) {
                    v.attr |= attr;
                    if (attr==First) v.layer=layer;
                    return v;
                }
                fatal(var.loc(), "conflicting OpenMP data-sharing clauses");
            }
            String id = std::to_string(items.size());
            items.push_back({var, attr, "__ftl_omp_type" + id, "__ftl_omp_out" + id, op, {}});
            items.back().layer=layer;
            return items.back();
        };
        Vec<Item> target_items, team_items;
        auto outer_item = [&](Vec<Item>& list, Token var, unsigned attr, unsigned layer) {
            for (auto& v:list) if (v.var.sym==var.sym) {
                if (merge_shared(v,attr,layer)) return;
                fatal(var.loc(),"conflicting OpenMP data-sharing clauses on one constituent");
            }
            String id = (layer==DN::Target ? "__ftl_target_item" : "__ftl_team_item") + std::to_string(list.size());
            list.push_back({var,attr,id,id+"_out",{},{}});
            list.back().layer=layer;
        };
        OmpSimdClauses<decltype(emit)> lanes{plan};
        OmpInductions<decltype(emit)> induction{plan,&induction_decls};
        while (!marker(i, end)) {
            if (target_region && accept("uses_allocators")) {
                allocation.parse_uses();
                if (kind() == Tok::Comma && marker(++i,end)) fatal(loc,"trailing comma on OpenMP directive");
                continue;
            }
            if (target_region && accept("in_reduction")) {
                take(Tok::LParen);
                String op=reductions.identifier(i,loc,!c);
                take(Tok::Colon);
                for (;;) {
                    auto& r=target_red.add(take(Tok::Ident),op);
                    if (kind()==Tok::LBrack) reductions.section(r,i,loc);
                    if (kind()!=Tok::Comma) break;
                    ++i;
                }
                take(Tok::RParen);
                if (kind()==Tok::Comma && marker(++i,end)) fatal(loc,"trailing comma on OpenMP directive");
                continue;
            }
            if ((target_region || parallel || simd) && accept("if")) {
                unsigned owner=0;
                auto expr=argument(DN::Target|DN::Parallel|DN::Simd,&owner);
                auto set_condition=[&](Vec<Token>& dest) {
                    if (!dest.empty()) fatal(loc,"repeated OpenMP if clause on a constituent");
                    dest=expr;
                };
                if (owner&DN::Target) set_condition(device.test);
                if (owner&DN::Parallel) set_condition(condition);
                if (owner&DN::Simd) set_condition(lanes.condition);
                if (kind()==Tok::Comma && marker(++i,end)) fatal(loc,"trailing comma on OpenMP directive");
                continue;
            }
            if (device.clause(names)) {
                if (kind() == Tok::Comma && marker(++i, end)) fatal(loc, "trailing comma on OpenMP directive");
                continue;
            }
            if (loop && (!generic || word("collapse")) && plan.clause(&names)) {
                if (kind() == Tok::Comma && marker(++i, end)) fatal(loc, "trailing comma on OpenMP directive");
                continue;
            }
            if (generic && binding == Binding::Unspecified && accept("bind")) {
                take(Tok::LParen);
                names.read(DN::Loop);
                if (accept("parallel")) binding = Binding::Parallel;
                else if (accept("teams")) binding = Binding::Teams;
                else if (accept("thread")) binding = Binding::Thread;
                else fatal(loc, "invalid OpenMP loop binding");
                take(Tok::RParen);
            } else if (parallel && team.clause(word,accept,expression)) {
                // The team clauses share the same encounter and entry points.
            } else if (parallel && !bind && accept("proc_bind")) {
                take(Tok::LParen);
                names.read(DN::Parallel);
                bind = accept("primary") || accept("master") ? 2 : accept("close") ? 3 : accept("spread") ? 4 : 0;
                if (!bind) fatal(loc, "invalid OpenMP proc_bind policy");
                take(Tok::RParen);
            } else if (masked && filter.empty() && accept("filter")) {
                filter = argument(DN::Masked);
            } else if (!parallel && !nowait && (workloop || single || sections || scope) && accept("nowait")) {
                nowait = true;
            } else if ((parallel || device.teams) && accept("default")) {
                take(Tok::LParen);
                unsigned layer=names.read(DN::Teams|DN::Parallel);
                if (!word("none") && !word("shared") && !word("private") && !word("firstprivate"))
                    fatal(loc, "unknown OpenMP default data-sharing attribute");
                String value=String(interner().name(in[i++].sym));
                auto assign_default=[&](String& dest) {
                    if (!dest.empty()) fatal(loc,"repeated OpenMP default on the same constituent");
                    dest=value;
                };
                if (parallel && (!layer || (layer&DN::Parallel))) assign_default(sharing);
                if (device.teams && (!layer || (layer&DN::Teams))) assign_default(team_sharing);
                take(Tok::RParen);
            } else if (loop && accept("order")) {
                lanes.order();
            } else if (simd && lanes.length.empty() && accept("simdlen")) {
                lanes.length = argument(DN::Simd);
            } else if (simd && lanes.safe.empty() && accept("safelen")) {
                lanes.safe = argument(DN::Simd);
            } else if (simd && accept("aligned")) {
                lanes.hint(true);
            } else if (simd && accept("nontemporal")) {
                lanes.hint(false);
            } else if ((simd || workloop || device.distribute) && !generic && accept("induction")) {
                for (Token v : induction.clause()) attribute(v,Induct|Last,"");
                plan.lastprivate = true;
            } else if ((simd || workloop) && accept("linear")) {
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
                if (!masked && !master && accept("allocate")) {
                    if (!lex_options.native_omp) fatal(loc, "OpenMP allocate requires -fopenmp");
                    allocation.parse(false);
                    if (kind() == Tok::Comma && marker(++i,end)) fatal(loc,"trailing comma on OpenMP directive");
                    continue;
                }
                if (!masked && !master && accept("private")) attr = Private;
                else if ((parallel || workloop || single || sections || scope || target_region || device.teams || device.distribute)
                         && accept("firstprivate")) attr = First;
                else if ((loop || sections) && accept("lastprivate")) attr = Last, plan.lastprivate = true;
                else if ((parallel || device.teams) && accept("shared")) attr = Shared;
                else if (parallel && accept("copyin")) attr = Copyin;
                else if (single && accept("copyprivate")) attr = Broadcast;
                else if ((parallel || loop || sections || scope || device.teams) && accept("reduction")) attr = Reduce;
                else fatal(loc, "unsupported or repeated OpenMP clause");
                take(Tok::LParen);
                String op;
                bool task_modifier = false;
                unsigned layer=0;
                if (attr==First) layer=names.read(DN::Target|DN::Teams|DN::Distribute|DN::Parallel
                    |DN::For|DN::Sections|DN::Single|DN::Scope);
                if (attr==Private) layer=names.read(~0u);
                if (attr==Shared) layer=names.read(DN::Teams|DN::Parallel);
                if (attr==Copyin || attr==Broadcast) names.read(attr==Copyin ? DN::Parallel : DN::Single);
                if (attr==Last) {
                    unsigned eligible=names.present&(DN::For|DN::Distribute|DN::Simd|DN::Sections|DN::Loop);
                    unsigned owner=names.read(eligible);
                    if (owner && owner!=eligible)
                        fatal(loc,"unsupported OpenMP lastprivate on a subset of a composite loop");
                }
                bool cond = attr == Last && at(i+1)==Tok::Colon && accept("conditional");
                if (cond) {
                    if (device.distribute) fatal(loc, "conditional OpenMP lastprivate on distribute");
                    take(Tok::Colon);
                }
                if (attr == Reduce) {
                    bool scan = at(i+1)==Tok::Comma && accept("inscan");
                    task_modifier = !scan && at(i+1)==Tok::Comma && accept("task");
                    if (scan || task_modifier || (at(i+1)==Tok::Comma && accept("default"))) take(Tok::Comma);
                    if (task_modifier && (!(parallel || workloop || sections || scope) || generic || simd || (device.mode && !target_region) || device.teams))
                        fatal(loc, "unsupported OpenMP task reduction construct");
                    ordinary_reduction |= !task_modifier;
                    if (has_reduction && scan != inscan) fatal(loc, "cannot mix inscan and ordinary OpenMP reductions");
                    has_reduction = true;
                    inscan = scan;
                    op = reductions.identifier(i,loc,!c);
                    take(Tok::Colon);
                }
                for (;;) {
                    Token var=take(Tok::Ident);
                    unsigned selected=layer;
                    if (attr==Private && selected) {
                        // private has the innermost-leaf property.
                        while (selected&(selected-1)) selected &= selected-1;
                    }
                    if (selected & DN::Target) outer_item(target_items,var,attr,DN::Target);
                    if (selected & (DN::Teams|DN::Distribute))
                        outer_item(team_items,var,attr,(selected & DN::Distribute) ? DN::Distribute : DN::Teams);
                    if (!layer || (selected&~(DN::Target|DN::Teams|DN::Distribute))) {
                        Item& item = attribute(var, attr, op, layer);
                        if (cond) item.conditional = 1;
                    }
                    if (attr == Reduce) {
                        auto& r = items.back().red;
                        r.id = std::to_string(items.size()-1);
                        r.task = task_modifier;
                        if (kind() == Tok::LBrack) reductions.section(r,i,loc);
                        if (task_modifier) {
                            items.back().task = true;
                            ++task_red.count;
                        }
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
        if (device.ancestor) {
            if (!(requirements.features & OmpRequirements::Reverse))
                fatal(loc, "OpenMP device(ancestor:) requires reverse_offload");
            if (!target_region || parallel || loop || device.teams || device.nowait || !device.deps.empty()
                || !device.test.empty() || !device.limit.empty() || !device.addresses.empty() || !allocation.specs.empty())
                fatal(loc, "invalid OpenMP construct or clause for device(ancestor:)");
        }
        const bool explicit_parallel = parallel;
        if (generic) {
            if (binding == Binding::Unspecified) {
                if (parallel) binding = Binding::Parallel;
                else if (device.teams) binding = Binding::Teams;
                else if (parent.region == Parallel) binding = Binding::Parallel;
                else if (parent.region == Teams) binding = Binding::Teams;
                else if (parent.region != Outside) binding = Binding::Thread;
                else fatal(loc, "standalone OpenMP loop requires a bind clause");
            }
            if (binding == Binding::Teams && (parallel || (!device.teams && parent.region != Outside && parent.region != Teams)))
                fatal(loc, "OpenMP loop bind(teams) must be strictly nested inside teams");
            if (binding == Binding::Parallel && parent.region == Simd && !parallel)
                fatal(loc, "invalid OpenMP loop bind(parallel) nested inside simd");
            if (inscan) fatal(loc, "invalid OpenMP loop reduction modifier");
            // A teams-bound loop distributes the logical space before
            // launching each team's workers. A thread-bound one is local.
            device.distribute = plan.distributed = binding == Binding::Teams;
            parallel |= device.distribute;
            workloop = binding != Binding::Thread;
            plan.serial = !workloop;
        }
        if (inscan && (!loop || (parallel && !workloop) || plan.scheduled || plan.ordered))
            fatal(loc, "OpenMP inscan requires an unordered loop without a schedule clause");
        if (nowait && broadcasts) fatal(loc, "OpenMP copyprivate and nowait are incompatible");
        if (nowait && task_red.count) fatal(loc, "OpenMP task reduction is incompatible with nowait");
        if (!workloop && (plan.scheduled || plan.ordered)) fatal(loc, "invalid standalone OpenMP SIMD clause");
        emit("{");
        auto target_first=[&](const Item& v) {
            if (!c && device.nowait && allocation.find(v.var.sym)) {
                emit("static_assert(std::is_trivially_copyable_v<std::remove_reference_t<decltype(");
                out.push_back(v.var);
                emit(")>>,\"non-trivial allocated target firstprivate with nowait is not supported\");");
            }
            device.first.push_back(v.var);
        };
        for (const auto& v:target_items) {
            if (any_of(device.maps,[&](const auto& m){return m.base_name(true) && m.base_name(true)->sym==v.var.sym;})
                || any_of(device.addresses,[&](const auto& x){return x.var.sym==v.var.sym;})
                || any_of(items,[&](const auto& m){return m.var.sym==v.var.sym &&
                    ((m.attr&(Last|Reduce)) || (!m.layer && ((m.attr&First) || !(parallel || device.teams || loop))));})
                || target_red.has(v.var.sym))
                fatal(v.var.loc(),"conflicting OpenMP target data clauses");
            omp_c_marker(out,v.var.loc(),"__ftl.omp.item");
            out.push_back(v.var);
            emit(";");
            if (v.attr==First) target_first(v);
        }
        for (const auto& v:team_items) for (const auto& inner:items)
            if (inner.var.sym==v.var.sym && !inner.layer &&
                (inner.attr==Shared || (inner.attr&First) || (!parallel && !loop)))
                fatal(v.var.loc(),"conflicting OpenMP teams data clauses");
        for (const auto& u:allocation.uses)
            if (any_of(target_items,[&](const auto& v){return v.var.sym==u.handle.sym;})
                || any_of(team_items,[&](const auto& v){return v.var.sym==u.handle.sym;}))
                fatal(u.handle.loc(),"conflicting OpenMP uses_allocators and data clauses");
        if (target_region) allocation.prepare_target(device,items,requirements.features&OmpRequirements::Allocators);
        allocation.prepare([&](u32 name) {
            if (any_of(target_items,[&](const auto& v){return v.var.sym==name;})
                || any_of(team_items,[&](const auto& v){return v.var.sym==name && v.attr!=Shared;}))
                return true;
            return any_of(items,[&](const auto& v) {
                return name==v.var.sym && (v.attr & (Private|First|Last|Reduce))
                    && !(v.attr & (Linear|Induct)) && !inscan && !v.task && !plan.index(name);
            });
        });
        for (auto& v : items) if (v.red.section)
            if (auto* spec=allocation.find(v.var.sym)) {
                v.red.allocator=spec->allocator_arg();
                v.red.alignment=spec->align_arg();
            }
        if (target_region) {
            for (const auto& v : items) if ((v.attr & First) && !v.layer) target_first(v);
            for (const auto& v:items) if (target_red.has(v.var.sym) &&
                (v.attr!=Reduce || v.task || v.red.section || !parallel))
                fatal(v.var.loc(),"conflicting OpenMP target in_reduction data attribute");
            target_red.prepare(device,i);
            for (const auto& v : items) if (v.attr & (Last|Reduce)) {
                if (none_of(device.maps, [&](const auto& m) { return m.base_name() && m.base_name()->sym == v.var.sym; }))
                    device.maps.push_back({{v.var},{},3});
            }
        }
        if (groups) {
            auto check_map=[&](const auto& m) {
                if (const Token* v=m.base_name()) {
                    omp_c_marker(out,v->loc(),"__ftl.omp.map.item");
                    out.push_back(*v);
                    emit(";");
                }
            };
            for (const auto& m:device.maps) check_map(m);
            for (const auto& g:device.iterated) for (const auto& m:g.items) check_map(m);
        }
        auto copy_item = [&](const Item& v, const String& source, bool write_back = false) {
            if (c) omp_c_marker(out, loc, "__ftl.omp.c.copy");
            emit(c ? "(" : "__ftl_omp_assign(");
            if (write_back) emit(source + ",");
            out.push_back(v.var);
            if (!write_back) emit("," + source);
            emit(");");
        };
        auto bind_item = [&](const Item& v) {
            emit(c ? "typedef __typeof__(" : "using " + v.type + " = std::remove_reference_t<decltype(");
            out.push_back(v.var);
            emit(c ? ") " + v.type + ";" : ")>;");
            if (v.needs_pointer()) {
                emit((c ? v.type : String("auto")) + "* " + v.outside + (c ? " = &" : " = __ftl_omp_address("));
                out.push_back(v.var);
                emit(c ? ";" : ");");
            }
        };
        auto firstprivate = [&](const Item& v) {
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
        };
        auto outer_decl=[&](const Item& v) {
            bind_item(v);
            emit(v.type);
            out.push_back(v.var);
            if (v.attr==First) firstprivate(v);
            else emit(";");
            allocation.bind(v.var);
        };
        // A cyclic distribution can assign the globally last iteration to
        // the first team. Freeze the shared input before *any* team writes
        // back, inside the target mapping and outside the league callback.
        bool league_snapshot = device.distribute && any_of(items,[](const auto& v) {
            return v.attr & (Linear|Induct);
        });
        if (league_snapshot && !device.teams && !device.chunk.empty())
            fatal(loc, "OpenMP cyclic induction requires a combined teams distribute construct");
        league_snapshot &= device.teams;
        Vec<String> league_inputs;
        auto start_target=[&]() {
            // Captured firstprivate objects already have their own storage,
            // unless the target requests a separate OpenMP allocator.
            for (const auto& v:target_items)
                if (v.attr==Private || allocation.find(v.var.sym)) outer_decl(v);
        };
        auto snapshot_teams = [&]() {
            start_target();
            if (!league_snapshot) return;
            usize pos = i;
            OmpLoopPlan<decltype(emit)> probe{in,out,pos,loc,begin,end,emit};
            probe.collapse = plan.collapse;
            if (any_of(items,[](const auto& v) { return v.attr & Linear; })) probe.read_dimensions();
            for (const auto& v : items) if (v.attr & (Linear|Induct)) {
                if (probe.index(v.var.sym)) continue;
                league_inputs.push_back(v.outside + "_team");
                emit((c ? "__auto_type " : "const auto ") + league_inputs.back() + " = ");
                out.push_back(v.var);
                emit(";");
            }
        };
        if (device.begin(snapshot_teams)) { emit("}"); return; }
        if (!device.teams) start_target();
        bool initial_group=groups && (target_region || device.teams);
        if (initial_group)
            emit("struct __ftl_omp_group __ftl_group={0};"
                 "struct __ftl_omp_group* __ftl_parent_group=__ftl_omp_group_root;"
                 "__ftl_omp_group_root=&__ftl_group; GOMP_taskgroup_start();");
        // A teams data environment is entered once per team, before
        // evaluating loop bounds and before any inner parallel region.
        bool team_scope = device.teams && !team_sharing.empty() && team_sharing != "shared";
        if (team_scope) {
            if (c) {
                omp_c_marker(out, loc, "__ftl.omp.c.team.body");
                emit("(");
            } else emit(team_sharing == "firstprivate" ? "__ftl_omp_team_scope_copy(" : "__ftl_omp_team_scope(");
            emit(team_sharing == "none" ? "[" : team_sharing == "firstprivate" ? "[=," : "[&,");
            emit(team_sharing == "private" ? "__ftl_omp_parallel_private_marker" : "__ftl_omp_parallel_marker");
            allocation.capture();
            if (team_sharing != "firstprivate") for (const auto& name : league_inputs) emit(", " + name);
            for (const auto& v:team_items) if (v.attr!=Private) {
                if (v.layer==DN::Distribute && !v.parent_shared && v.attr==First) {
                    if (team_sharing!="none")
                        fatal(v.var.loc(),"OpenMP distribute firstprivate requires a shared teams variable");
                    continue;
                }
                emit(", &");
                out.push_back(v.var);
            }
            for (const auto& v : items) if (v.attr != Private && !v.layer) {
                if (any_of(team_items,[&](const auto& m){return m.var.sym==v.var.sym;})) continue;
                emit(", &");
                out.push_back(v.var);
            }
            emit(c ? "] {" : "]() mutable {");
        }
        // A teams or distribute copy is visible to the whole nested
        // parallel region. Bind its source before declaring the shadow.
        for (const auto& v:team_items) {
            omp_c_marker(out,v.var.loc(),v.attr==Shared ? "__ftl.omp.referenced" : "__ftl.omp.item");
            out.push_back(v.var);
            emit(";");
            if (v.attr!=Shared) outer_decl(v);
        }
        if (generic && device.teams) for (auto& v : items) if (v.attr == First && !v.layer) {
            omp_c_marker(out, v.var.loc(), "__ftl.omp.item");
            out.push_back(v.var);
            emit(";");
            bind_item(v);
            emit(v.type);
            out.push_back(v.var);
            firstprivate(v);
            allocation.bind(v.var);
            v.attr = Shared;
        }
        lanes.apply_order();
        if (simd || !lanes.steps.empty()) lanes.declare();
        // A combined parallel loop evaluates its bounds and chunk in
        // the parallel data environment. Taskloops keep encounter-time
        // evaluation and capture the resulting iteration space.
        const bool worker_bounds = parallel && (workloop || generic) && !device.distribute;
        OmpDoacross<decltype(emit)> across{plan, emit};
        if (plan.ordered) {
            across.prepare(statement_end);
            if (plan.doacross && (simd || device.distribute))
                fatal(loc, "invalid OpenMP doacross on simd or distribute");
        }
        if (worker_bounds) plan.read_dimensions();
        else if (loop) plan.declare();
        for (const auto* list:{&target_items,&team_items}) for (const auto& v:*list)
            if (plan.index(v.var.sym) && v.attr!=Private)
                fatal(v.var.loc(),"invalid OpenMP iteration variable clause");
        if (plan.braces) plan.check_nest(statement_end, inscan);
        induction.declare_steps(inscan);
        device.partition();
        // SIMD iteration variables declared outside the loop are implicitly
        // linear (or lastprivate for collapse), unless explicitly private.
        if (simd) for (const auto& d : plan.dims) {
            if (!d.decl.empty() || any_of(items, [&](const Item& v) { return v.var.sym == d.var.sym; })) continue;
            attribute(d.var, Last, "").implicit_simd_index = true;
            plan.lastprivate = true;
        }
        bool barrier_before = false;
        for (auto& v : items) {
            if (generic && (v.attr & Last) && !plan.index(v.var.sym))
                fatal(v.var.loc(), "OpenMP loop lastprivate requires an associated iteration variable");
            if (plan.index(v.var.sym) && v.attr != Private && v.attr != Last && !(v.attr & Linear))
                fatal(v.var.loc(), "invalid OpenMP iteration variable clause");
            if (plan.index(v.var.sym) && v.attr == Private) continue;
            if (v.conditional) {
                if (plan.index(v.var.sym)) v.conditional = 0;
                else {
                    if (inscan || (!parallel && plan.doacross))
                        fatal(v.var.loc(), "unsupported OpenMP conditional lastprivate combination");
                    v.conditional = ++conditional.count;
                }
            }
            if (lex_options.native_omp) {
                Token check = v.var;
                check.sym = interner().intern(v.attr == Shared ? "__ftl.omp.referenced"
                    : v.attr == Copyin ? "__ftl.omp.copyin" : v.attr == Broadcast
                    ? "__ftl.omp.copyprivate" : (generic ? !explicit_parallel && !device.teams && workloop && v.attr == Reduce
                        : !parallel && (((workloop || sections || single || scope) && (v.attr & (First | Last)))
                            || ((workloop || sections || scope) && v.attr == Reduce && !v.red.section)))
                    && !v.implicit_simd_index ? "__ftl.omp.workshared" : "__ftl.omp.item");
                out.push_back(check);
                out.push_back(v.var);
                emit(";");
            }
            if (v.attr == Shared) continue;
            if (v.task) {
                task_ops.prepare(v,i,barrier_before);
                continue;
            }
            if (v.red.section) {
                reductions.bind(v,i,barrier_before);
                continue;
            }
            bind_item(v);
            if (v.attr & Induct) induction.snapshot(v,league_snapshot);
            if ((v.attr & Linear) && !plan.index(v.var.sym)) lanes.snapshot(v.type,v.outside,league_snapshot);
            if (v.attr == Reduce) reductions.bind(v,i,barrier_before);
        }
        if (task_red.count) task_red.descriptor(parallel);
        conditional.prepare(parallel, workloop || sections);
        if (parallel) {
            team.prepare(widths,count_id);
            bool by_val = sharing == "firstprivate";
            if (groups) emit("struct __ftl_omp_group* __ftl_binding=__ftl_omp_group_root;");
            if (c) {
                if (task_red.count) emit("unsigned __ftl_work_threads;");
                omp_c_marker(out, loc, task_red.count ? (by_val ? "__ftl.omp.c.red.first" : "__ftl.omp.c.red")
                                                   : (by_val ? "__ftl.omp.c.first" : "__ftl.omp.c.run"));
                emit("(");
            } else if (task_red.count)
                emit(String("unsigned __ftl_work_threads = __ftl_omp_run_red<") + (by_val ? "true" : "false") + ">(");
            else emit(by_val ? "__ftl_omp_run_copy(" : "__ftl_omp_run(");
            if (!condition.empty()) {
                emit("(");
                copy(condition);
                emit(") ?");
            }
            team.requested();
            if (!condition.empty()) emit(": 1");
            emit(", " + std::to_string(bind) + ", ");
            if (task_red.count) emit(c ? "&__ftl_work_threads, " : "__ftl_work_group, ");
            emit("[");
            bool explicit_only = sharing == "none";
            if (!explicit_only) emit(by_val ? "=," : "&,");
            emit(sharing == "private" ? "__ftl_omp_parallel_private_marker" : "__ftl_omp_parallel_marker");
            if (groups) emit(", __ftl_binding");
            if (task_red.count) emit(", __ftl_work_group");
            if (conditional.shared) emit(", __ftl_last_mem");
            if (!by_val) team.capture(widths);
            allocation.capture();
            for (const auto& v : items) {
                if (v.attr == Shared && (explicit_only || by_val || sharing == "private")) {
                    emit(", &");
                    out.push_back(v.var);
                } else if ((explicit_only || sharing == "private") && v.needs_pointer()) emit(", " + v.outside);
                if ((explicit_only || sharing == "private") && v.red.section) emit(", "+v.red.lo()+", "+v.red.count());
                if ((explicit_only || sharing == "private") && v.task && !v.red.section) emit(", "+v.red.count());
            }
            if (!by_val) {
                induction.capture();
                if (loop && !worker_bounds) plan.capture();
                for (usize k = 0; k < lanes.steps.size(); ++k) emit(", " + lanes.step_name(k));
                for (const auto& v : items)
                    if ((v.attr & (Linear|Induct)) && !plan.index(v.var.sym)) emit(", " + v.outside + "_base");
            }
            emit(c ? "] {" : by_val ? "]() mutable {" : "]() {");
            team.enter(widths);
            if (groups) emit("struct __ftl_omp_group* __ftl_previous=__ftl_omp_group_root;"
                             "__ftl_omp_group_root=__ftl_binding;");
            if (cancellable) emit("{");
            if (task_red.count) task_red.bind();
        } else if (single) {
            // The selected thread publishes this table to its peers. It
            // must remain live until the barrier after their assignments.
            if (broadcasts) emit("void* __ftl_copy[" + std::to_string(broadcasts) + "];");
            emit("{");
        } else if (master || masked) {
            if (filter.empty()) emit("if (omp_get_thread_num() == 0) {");
            else {
                emit(c ? "__auto_type __ftl_filter = (" : "const auto __ftl_filter = (");
                copy(filter);
                emit(");");
                if (c) emit(omp_c_integral("__ftl_filter"));
                else emit("static_assert(std::is_integral_v<decltype(__ftl_filter)> || std::is_enum_v<decltype(__ftl_filter)>,"
                          "\"expected integral OpenMP filter expression\");");
                emit("if (omp_get_thread_num() == __ftl_filter) {");
            }
        } else emit("{");
        for (const auto& v : items) {
            if (v.attr == Shared || v.attr == Broadcast || v.task || plan.index(v.var.sym)) continue;
            if (explicit_parallel && (v.attr&First) && !v.parent_shared &&
                (v.layer==DN::For || v.layer==DN::Sections)) {
                if (sharing=="none") {
                    omp_c_marker(out,v.var.loc(),"__ftl.omp.referenced");
                    out.push_back(v.var);
                    emit(";");
                } else if (sharing=="private" || sharing=="firstprivate")
                    fatal(v.var.loc(),"OpenMP worksharing firstprivate requires a shared parallel variable");
            }
            // A standalone target's worker already owns the firstprivate
            // snapshot. Do not invoke a second copy constructor in its body.
            if (target_region && !parallel && !device.teams && !loop && v.attr == First && !allocation.find(v.var.sym)) continue;
            if (v.attr & (Linear|Induct)) {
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
            if (v.attr == Reduce) {
                if (!inscan) reductions.init(v);
                if (!v.red.section) allocation.bind(v.var,false,!c && v.red.custom ? v.red.storage() : "");
                continue;
            }
            if (v.conditional) conditional.declare(v);
            emit(v.type);
            out.push_back(v.var);
            if (v.attr & First) {
                firstprivate(v);
                if (v.attr & Last) barrier_before = true;
            } else emit(";");
            allocation.bind(v.var);
            if (v.conditional) conditional.mark(v);
        }
        if (worker_bounds) plan.emit_bounds();
        if (barrier_before && (parallel || workloop || sections || scope)) barrier();
        String red_cancel;
        if (task_red.count && !parallel) {
            if (team_exit && cancellable) team_exit = &red_cancel;
            if (scope) {
                emit("GOMP_scope_start(__ftl_work_group);");
                task_red.bind();
            }
        }
        // Each encountering implicit task constructs its private items.
        // Only the winner executes the associated structured block.
        if (single) {
            if (broadcasts) emit("void** __ftl_from = (void**)GOMP_single_copy_start(); if (!__ftl_from) {");
            else emit("if (GOMP_single_start()) {");
        }
        auto last = [&]() {
            for (const auto& v : items) if ((v.attr & Last) && !v.conditional) {
                if (plan.index(v.var.sym)) emit("*" + v.outside + " = " + plan.after_index(v.var.sym) + ";");
                else if (v.attr & Induct) induction.publish(v);
                else copy_item(v, "*" + v.outside, true);
            }
        };
        if (sections) {
            take(Tok::LBrace);
            // One lexical section can consist of several statements.
            // A section marker in a nested block belongs to that block.
            Vec<usize> ends;
            auto section = [&](usize p) { return marker(p, begin) && marker(p+1,interner().intern("section")); };
            for (usize p = i; at(p) != Tok::RBrace;) {
                if (section(p)) {
                    if (!marker(p+2, end)) fatal(loc, "unexpected OpenMP section clause");
                    p += 3;
                }
                if (section(p) || at(p) == Tok::RBrace) fatal(loc, "empty OpenMP section");
                do { p = statement_end(statement_end, p, 0); } while (!section(p) && at(p) != Tok::RBrace);
                ends.push_back(p);
            }
            usize count = ends.size();
            if (!count) fatal(loc, "empty OpenMP sections construct");
            if ((task_red.count && !parallel) || conditional.scratch) {
                emit("unsigned __ftl_part=GOMP_sections2_start(" + std::to_string(count)
                     + (task_red.count ? ",__ftl_work_group," : ",0,")
                     + (conditional.scratch ? "&__ftl_last_mem" : "0") + ");");
                if (task_red.count) task_red.bind();
            } else emit("unsigned __ftl_part=GOMP_sections_start(" + std::to_string(count) + ");");
            emit("for (; __ftl_part; __ftl_part=GOMP_sections_next()) switch (__ftl_part) {");
            for (usize n = 1; n <= count; ++n) {
                if (section(i)) i += 3;
                emit("case " + std::to_string(n) + ": {");
                conditional.reset();
                body(i, false, Sections, ends[n-1]);
                conditional.collect("__ftl_part");
                if (n == count) last();
                emit("break; }");
            }
            take(Tok::RBrace);
            emit("}");
            if (!leave.empty()) emit(leave + ":;");
            conditional.publish();
            emit("GOMP_sections_end_nowait();");
        } else if (inscan) {
            if (!plan.transforms.empty()) fatal(loc, "unsupported OpenMP scan on transformed loop");
            if (kind()!=Tok::LBrace) fatal(loc,"expected a compound OpenMP scan loop body");
            reductions.scan(i, group_end(i), plan, items, [&](usize pos, usize stop) {
                body(pos, false, workloop ? Workshare : Simd, stop);
                if (pos != stop) fatal(loc, "OpenMP scan must separate structured blocks");
            }, last);
        } else if (loop) {
            if (simd) lanes.worker_condition();
            usize before = out.size();
            if (plan.doacross) across.open(task_red.count && !parallel, [&] { task_red.bind(); });
            else if ((task_red.count && !parallel) || conditional.scratch) task_red.open_loop(plan, conditional.scratch);
            else plan.open(true);
            // A linear variable is private to the generated floor iteration.
            // Its successive points must see one another's updates.
            for (const auto& v : items) if ((v.attr & Linear) && !plan.index(v.var.sym))
                lanes.initialize(v.var, v.type, v.outside, v.op);
            for (const auto& v : items) if (v.attr & Induct) induction.initialize(v);
            plan.open_points();
            // Bind the reduction list to the generated iteration loop, not
            // to its enclosing schedule, the worker or a nested user loop.
            if ((simd || generic) && lanes.enabled()) {
                Vec<Token> marks;
                if (!lanes.dynamic() && plan.transforms.empty()) lanes.mark(marks, in[i], true);
                if (has_reduction) for (const auto& v : items)
                    if (v.attr == Reduce && v.op == "+" && !v.red.custom && !v.red.section) lanes.mark(marks, v.var);
                lanes.attach(before, marks);
            }
            // A continue on the logical last iteration must still copy out.
            conditional.reset();
            bool guard_last = plan.lastprivate && !plan.nest_open;
            if (guard_last) emit("do {");
            if (plan.doacross) ordered_plan = &across;
            body(i, true, plan.ordered ? OrderedLoop : generic ? Concurrent : simd ? Simd : Workshare);
            if (guard_last) emit("} while (0);");
            plan.close_nest();
            if (plan.lastprivate) {
                conditional.collect("(__ftl_i+1)");
                emit("if (__ftl_i == ");
                emit(plan.distributed ? "__ftl_total-1" : "__ftl_n-1");
                plan.transform_last();
                if (plan.doacross) across.last();
                emit(") {");
                last();
                emit("}");
            }
            if (plan.doacross) across.close(task_red.count && !parallel);
            else plan.close(leave, conditional.scratch);
            conditional.publish();
            if (conditional.scratch || (task_red.count && !parallel && !plan.dispatch() && !plan.doacross)) emit("GOMP_loop_end_nowait();");
            if (simd && !workloop && plan.dims.size() == 1) {
                const auto& d = plan.dims.front();
                if (d.decl.empty()) for (const auto& v : items) if (v.var.sym == d.var.sym && (v.attr & Last))
                    emit("if (!__ftl_n) *" + v.outside + " = " + d.lo + ";");
            }
        } else body(i, false, parallel ? Parallel : single ? Single : scope ? Scope : device.teams ? Teams :
                         device.ancestor ? ReverseTarget : target_region ? Target : device.mode ? parent.region : Masked);
        if (ordinary_reduction && !inscan) {
            bool sync = parallel || workloop || sections || scope;
            if (sync) emit("GOMP_atomic_start();");
            for (const auto& v : items) if (v.attr == Reduce && !v.task) reductions.combine(v);
            if (sync) emit("GOMP_atomic_end();");
            if (c) for (const auto& v : items) if (v.red.section && !v.task) {
                if (v.red.allocator.empty()) emit("__ftl_omp_c_red_free("+v.red.storage()+");");
                else emit("omp_free("+v.red.storage()+","+v.red.allocator+");");
            }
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
        if (single) emit("}");
        if (parallel) {
            if (cancellable) emit("}");
            if (!worker_exit.empty()) emit(worker_exit + ":;");
            // Tasks may run on any worker during the final barrier. Keep the
            // team's binding installed until all of them have completed.
            if (groups) emit("if (__ftl_binding) GOMP_barrier_cancel(); __ftl_omp_group_root=__ftl_previous;");
            emit("});");
        } else {
            emit("}");
            if (!nowait && (workloop || sections || single || scope)) barrier();
            if (nowait && workloop && barrier_before && cancellable && team_exit)
                emit("if (GOMP_cancellation_point(1)) goto " + target(*team_exit) + ";");
        }
        if (task_red.count) {
            task_red.finish(parallel);
            if (!red_cancel.empty())
                emit("if (0) {" + red_cancel + ": GOMP_workshare_task_reduction_unregister(1); goto "
                     + target(*parent.team_exit) + ";}");
        }
        device.close(team_scope,initial_group);
        target_red.finish();
        emit("}");
    };
    for (usize i = base; i < in.size();) {
        if (marker(i, begin)) directive(directive, i, Context{});
        else out.push_back(in[i++]);
    }
    if (!target_regions.empty()) fatal(target_regions.back(), "missing OpenMP end declare target");
    if (!variant_regions.empty()) fatal(variant_regions.back(), "missing OpenMP end declare variant");
    if (!assumption_regions.empty()) fatal(assumption_regions.back(), "missing OpenMP end assumes");
    lx.tokens.swap(out);
}
