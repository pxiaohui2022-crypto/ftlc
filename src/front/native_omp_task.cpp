// MIT License, see LICENSE
#include "front/native_omp_depend.h"
#include "front/native_omp_transparent.h"
// Each firstprivate VLA lives in the variable-sized tail of a libgomp
// task packet. This gives undeferred tasks, deferred tasks, cancelled
// tasks and taskloop chunks the same lifetime without extra allocations.
static constexpr StringView omp_task_vla_runtime = R"(
static inline long __ftl_omp_task_bytes(unsigned long n, const unsigned long* info) {
    unsigned long limit=~0UL>>1;
    for (unsigned long i=0; i<info[0]; ++i) {
        unsigned long bytes=info[3*i+2], mask=info[3*i+3]-1;
        if (!bytes || mask>limit-n || bytes>limit-n-mask) __builtin_trap();
        n+=mask+bytes;
    }
    return (long)n;
}
static inline void __ftl_omp_task_arrays(void* fields, void* tail, const unsigned long* info) {
    unsigned long pos=(unsigned long)tail;
    for (unsigned long i=0; i<info[0]; ++i) {
        unsigned long bytes=info[3*i+2], mask=info[3*i+3]-1;
        void* slot=(char*)fields+info[3*i+1];
        void* src;
        __builtin_memcpy(&src,slot,sizeof(src));
        pos=(pos+mask)&~mask;
        __builtin_memcpy((void*)pos,src,bytes);
        __builtin_memcpy(slot,&pos,sizeof(pos));
        pos+=bytes;
    }
}
)";
static constexpr StringView omp_c_task_vla_runtime = R"(
extern void GOMP_task(void*,void*,void*,long,long,_Bool,unsigned,void**,int,void*) __attribute__((__nothrow__));
extern void GOMP_taskloop_ull(void*,void*,void*,long,long,unsigned,unsigned long,int,
                             __ftl_omp_u64,__ftl_omp_u64,__ftl_omp_u64) __attribute__((__nothrow__));
struct __ftl_omp_packet {
    void* event;
    void* src;
    unsigned long size;
    const unsigned long* info;
};
static void __ftl_omp_copy_task(void* dst, void* data) {
    struct __ftl_omp_packet* p=(struct __ftl_omp_packet*)data;
    __builtin_memcpy(dst,p->src,p->size);
    if (p->event) __builtin_memcpy(dst,&p->event,sizeof(p->event));
    __ftl_omp_task_arrays(dst,(char*)dst+p->size,p->info);
}
static inline void __ftl_omp_run_task(void* fn,void* src,const unsigned long* info,long size,long align,
                                     _Bool deferred,unsigned flags,void** deps,int priority,void* event) {
    struct __ftl_omp_packet data={0,src,size,info};
    GOMP_task(fn,&data,(void*)&__ftl_omp_copy_task,__ftl_omp_task_bytes(size,info),align,
              deferred,flags,deps,priority,event);
}
static inline void __ftl_omp_run_taskloop(void* fn,void* src,const unsigned long* info,long size,long align,
                                         unsigned flags,unsigned long chunk,int priority,
                                         __ftl_omp_u64 b,__ftl_omp_u64 e,__ftl_omp_u64 step) {
    struct __ftl_omp_packet data={0,src,size,info};
    GOMP_taskloop_ull(fn,&data,(void*)&__ftl_omp_copy_task,__ftl_omp_task_bytes(size,info),align,
                      flags,chunk,priority,b,e,step);
}
)";
// The task packet is a closure whose values are snapshotted on encounter.
// Only trivially copyable fields enter the null-copy-function libgomp ABI.
static constexpr StringView omp_task_prelude = R"(
extern "C" void GOMP_task(void*, void*, void*, long, long, bool, unsigned, void**, int, void*) noexcept;
extern "C" void GOMP_taskloop_ull(void*, void*, void*, long, long, unsigned, unsigned long, int,
                                  unsigned long long, unsigned long long, unsigned long long) noexcept;
extern "C" void GOMP_taskgroup_start() noexcept;
extern "C" void GOMP_taskgroup_reduction_register(unsigned long*) noexcept;
extern "C" void GOMP_taskgroup_reduction_unregister(unsigned long*) noexcept;
extern "C" void GOMP_task_reduction_remap(unsigned long, unsigned long, void**) noexcept;
extern "C" void GOMP_taskgroup_end() noexcept;
extern "C" void GOMP_taskwait() noexcept;
extern "C" void GOMP_taskwait_depend(void**) noexcept;
extern "C" void GOMP_taskwait_depend_nowait(void**) noexcept;
extern "C" void GOMP_taskyield() noexcept;
struct __ftl_omp_dep_owner {
    void** p;
    ~__ftl_omp_dep_owner() { if (p) __ftl_omp_red_free(p); }
};
template<class T, class E> struct __ftl_omp_first {
    T* p;
    alignas(T) unsigned char storage[sizeof(T)];
    __ftl_omp_first(const __ftl_omp_first& src) : p((T*)storage) {
        for (unsigned long k = 0; k < sizeof(T); k += sizeof(E)) {
            E* from = (E*)((unsigned char*)src.p + k);
            if constexpr (std::is_constructible_v<E,const E&>) new(storage + k) E((const E&)*from);
            else new(storage + k) E(*from);
        }
    }
    ~__ftl_omp_first() {
        if ((void*)p == (void*)storage)
            for (unsigned long k = sizeof(T); k; k -= sizeof(E))
                ((E*)(storage + k - sizeof(E)))->~E();
    }
};
template<class F> static void __ftl_omp_worker_construct(void* dst, void* src) {
    new(dst) F(*static_cast<F*>(src));
    if constexpr (requires(F& f) { f.__ftl_omp_vlas; })
        __ftl_omp_task_arrays(dst,(char*)dst+sizeof(F),static_cast<F*>(src)->__ftl_omp_vlas);
}
template<class F> static void __ftl_omp_worker_owned(void* p) {
    F* f = static_cast<F*>(p);
    (*f)();
    f->~F();
}
template<class F> static void __ftl_omp_run_task(bool deferred, unsigned flags, void** deps, int priority, void* event, const F& f) {
    if constexpr (requires { f.__ftl_omp_vlas; })
        GOMP_task((void*)&__ftl_omp_worker_owned<F>, (void*)&f, (void*)&__ftl_omp_worker_construct<F>,
                  __ftl_omp_task_bytes(sizeof(F),f.__ftl_omp_vlas), alignof(F), deferred, flags, deps, priority, event);
    else if constexpr (std::is_trivially_copyable_v<F>)
        GOMP_task((void*)&__ftl_omp_worker<F>, (void*)&f, nullptr, sizeof(F), alignof(F),
                  deferred, flags, deps, priority, event);
    else
        GOMP_task((void*)&__ftl_omp_worker_owned<F>, (void*)&f, (void*)&__ftl_omp_worker_construct<F>,
                  sizeof(F), alignof(F), deferred, flags, deps, priority, event);
}
template<class F> struct __ftl_omp_taskloop_data {
    unsigned long long first, last;
    F body;
};
template<class F> static void __ftl_omp_worker_taskloop(void* p) {
    auto* a = static_cast<__ftl_omp_taskloop_data<F>*>(p);
    if constexpr (std::is_trivially_copyable_v<F>) {
        F f = a->body;
        f(a->first, a->last);
    } else {
        a->body(a->first, a->last);
        a->body.~F();
    }
}
template<class F> static void __ftl_omp_worker_construct_loop(void* dst, void* src) {
    using D = __ftl_omp_taskloop_data<F>;
    new(dst) D{0, 0, *static_cast<F*>(src)};
    if constexpr (requires(F& f) { f.__ftl_omp_vlas; })
        __ftl_omp_task_arrays(&static_cast<D*>(dst)->body,(char*)dst+sizeof(D),static_cast<F*>(src)->__ftl_omp_vlas);
}
template<class F> static void __ftl_omp_run_taskloop(unsigned flags, unsigned long chunk, int priority,
                                                    unsigned long long n, const F& f) {
    using D = __ftl_omp_taskloop_data<F>;
    if constexpr (requires { f.__ftl_omp_vlas; })
        GOMP_taskloop_ull((void*)&__ftl_omp_worker_taskloop<F>, (void*)&f, (void*)&__ftl_omp_worker_construct_loop<F>,
                          __ftl_omp_task_bytes(sizeof(D),f.__ftl_omp_vlas), alignof(D), flags, chunk, priority, 0, n, 1);
    else if constexpr (std::is_trivially_copyable_v<F>) {
        D data{0, 0, f};
        GOMP_taskloop_ull((void*)&__ftl_omp_worker_taskloop<F>, &data, nullptr, sizeof(D), alignof(D),
                          flags, chunk, priority, 0, n, 1);
    } else
        GOMP_taskloop_ull((void*)&__ftl_omp_worker_taskloop<F>, (void*)&f, (void*)&__ftl_omp_worker_construct_loop<F>,
                          sizeof(D), alignof(D), flags, chunk, priority, 0, n, 1);
}
)";

// Split only combined constructs whose middle component is masked or
// master. Reuse the ordinary structured-region parser for every component.
// Data clauses follow OpenMP 5.2 17.2. A taskloop firstprivate, lastprivate
// or reduction item is shared on the enclosing parallel construct.
static void omp_task_split(Vec<Token>& tokens, usize first, u32 begin, u32 end) {
    auto at = [&](usize j) { return j < tokens.size() ? tokens[j].kind : Tok::Eof; };
    auto marker = [&](usize j, u32 s) { return at(j) == Tok::Ident && tokens[j].sym == s; };
    auto word = [&](usize j) -> StringView {
        if (at(j) == Tok::Ident) return interner().name(tokens[j].sym);
        if (at(j) >= Tok::KwInt && at(j) <= Tok::KwNoexcept) return keyword_text(at(j));
        return {};
    };
    Vec<Token> result;
    usize copied = 0;
    for (usize j = first; j < tokens.size(); ++j) {
        if (!marker(j, begin)) continue;
        bool parallel = word(j + 1) == "parallel";
        usize mid = j + 1 + parallel;
        if (word(mid) != "masked" && word(mid) != "master") continue;
        bool loop = word(mid + 1) == "taskloop";
        if (!parallel && !loop) continue;
        Vec<Token> team, mask, task;
        if (parallel) team.push_back(tokens[j + 1]);
        mask.push_back(tokens[mid]);
        if (loop) task.push_back(tokens[mid + 1]);
        usize k = mid + 1 + loop;
        bool simd = loop && word(k) == "simd";
        if (simd) task.push_back(tokens[k++]);
        usize collapse = 0;
        Vec<Token> shared;
        auto share = [&](Token var) {
            if (none_of(shared, [&](const Token& t) { return t.sym == var.sym; })) shared.push_back(var);
        };
        while (!marker(k, end)) {
            usize a = k;
            StringView c = word(k);
            if (c.empty()) fatal(tokens[j].loc(), "invalid OpenMP combined clause");
            if (at(++k) == Tok::LParen) {
                int depth = 1;
                while (depth) {
                    if (at(++k) == Tok::Eof || marker(k, end))
                        fatal(tokens[j].loc(), "unterminated OpenMP combined clause");
                    depth += at(k) == Tok::LParen ? 1 : at(k) == Tok::RParen ? -1 : 0;
                }
                ++k;
            }
            auto route = [&](Vec<Token>& dest) { dest.insert(dest.end(), tokens.begin() + a, tokens.begin() + k); };
            if (c == "filter") route(mask);
            else if (!parallel) route(task);
            else if (!loop || c == "num_threads" || c == "proc_bind" || c == "copyin"
                || c == "safesync" || c == "message" || c == "severity") route(team);
            else if (c == "if") {
                bool modifier = a + 3 < k && at(a + 3) == Tok::Colon;
                if (!modifier || word(a + 2) == "parallel") route(team);
                if (!modifier || word(a + 2) != "parallel") route(task);
            } else {
                route(task);
                if (c == "collapse") collapse = a;
                if (c == "default") route(team);
                if (c == "shared" || c == "firstprivate" || c == "lastprivate" || c == "reduction"
                    || c == "linear" || c == "induction") {
                    usize v = a + (c == "reduction" ? 4 : 2);
                    if (c == "induction") {
                        int depth = 0;
                        for (; v < k; ++v) {
                            if (!depth && at(v) == Tok::Colon) { ++v; break; }
                            depth += nesting(at(v));
                        }
                    }
                    for (; v + 1 < k; v += 2) {
                        if (at(v) == Tok::Ident) share(tokens[v]);
                        if (at(v + 1) != Tok::Comma) break;
                    }
                }
            }
            if (at(k) == Tok::Comma && marker(++k, end)) fatal(tokens[j].loc(), "trailing comma in OpenMP combined clause");
        }
        if (parallel && simd) {
            // External iteration variables implicitly have to be written
            // back. Resolve their outer binding even with default(none).
            usize pos = collapse;
            auto no_emit = [](StringView) {};
            OmpLoopPlan<decltype(no_emit)> probe{tokens, result, pos, tokens[j].loc(), begin, end, no_emit};
            if (collapse) probe.clause();
            pos = k+1;
            probe.read_dimensions();
            for (const auto& d : probe.dims) if (d.decl.empty()) share(d.var);
        }
        if (!shared.empty()) {
            auto add = [&](Tok kind, u32 sym = 0) {
                Token t = tokens[j];
                t.kind = kind;
                t.spelling = 0;
                t.ival = 0;
                t.sym = sym;
                team.push_back(t);
            };
            add(Tok::Ident, interner().intern("shared"));
            add(Tok::LParen);
            for (usize n = 0; n < shared.size(); ++n) {
                if (n) add(Tok::Comma);
                team.push_back(shared[n]);
            }
            add(Tok::RParen);
        }
        result.insert(result.end(), tokens.begin() + copied, tokens.begin() + j);
        for (auto* part : {&team, &mask, &task}) if (!part->empty()) {
            result.push_back(tokens[j]);
            result.insert(result.end(), part->begin(), part->end());
            result.push_back(tokens[k]);
        }
        copied = k + 1;
        j = k;
    }
    if (copied) {
        result.insert(result.end(), tokens.begin() + copied, tokens.end());
        tokens.swap(result);
    }
}

template<class Emit, class Item>
static void omp_task_check(const Emit& emit, const Item& v) {
    if (!lex_options.cxx)
        emit("_Static_assert((__builtin_classify_type((" + v.type + ")0)==1 || __builtin_classify_type(("
             + v.type + ")0)==8) && sizeof(" + v.type + ")<=8, \"expected arithmetic OpenMP task reduction\");");
    else
        emit("static_assert(std::is_arithmetic_v<" + v.type + "> && sizeof(" + v.type
             + ") <= 8, \"expected arithmetic OpenMP task reduction\");");
}

#include "front/native_omp_target_reduction.h"

// Consume one task construct. The enclosing dispatcher owns structured-block
// validation and recursive expansion of directives inside the task.
template<class Emit, class Body, class Skip>
static bool omp_task_directive(const Vec<Token>& in, usize& i, u32 begin, u32 end, SrcLoc loc,
                               Vec<Token>& out, const Emit& emit, const Body& body, const String& leave, const Skip& skip,
                               OmpTaskReduction<Emit>& ops, const Vec<OmpInductionDecl>& induction_decls) {
    auto kind = [&]() { return i < in.size() ? in[i].kind : Tok::Eof; };
    auto name = [&]() -> StringView {
        if (kind() == Tok::Ident) return interner().name(in[i].sym);
        if (kind() >= Tok::KwInt && kind() <= Tok::KwNoexcept)
            return interner().name(u32(S_kw_Int) + u32(kind()) - u32(Tok::KwInt));
        return {};
    };
    auto marker = [&](u32 s) { return kind() == Tok::Ident && in[i].sym == s; };
    auto accept = [&](Tok k) {
        if (kind() != k) return false;
        ++i;
        return true;
    };
    auto take = [&](Tok k) {
        if (marker(end) || !accept(k)) fatal(loc, "invalid OpenMP task clause or loop");
        return in[i - 1];
    };
    StringView directive = name();
    OmpDependPlan<const Emit> deps{in,out,i,loc,end,emit};
    if (directive == "depobj") { ++i; deps.depobj(); return true; }
    bool loop = directive == "taskloop", wait = directive == "taskwait";
    bool graph = directive == "taskgraph";
    if (!loop && !wait && !graph && directive != "task" && directive != "taskgroup" && directive != "taskyield") return false;
    bool c_lang = !lex_options.cxx;
    ++i;
    if (directive == "taskyield") {
        if (!marker(end)) fatal(loc, "unexpected OpenMP taskyield clause");
        ++i;
        emit("GOMP_taskyield();");
        return true;
    }
    bool group = directive == "taskgroup";
    bool simd = loop && name() == "simd";
    if (simd) ++i;
    OmpLoopPlan<const Emit> plan{in, out, i, loc, begin, end, emit};
    OmpSimdClauses<const Emit> lanes{plan};
    OmpInductions<const Emit> induction{plan,&induction_decls};
    OmpAllocatePlan<const Emit> allocation{in,out,i,loc,end,emit};

    // GOMP_TASK_FLAG_* from GCC's gomp-constants.h. The taskloop uses a
    // normalized increasing unsigned induction even for descending loops.
    enum : unsigned {
        Untied = 1, Final = 2, Mergeable = 4, Depend = 8, Priority = 16,
        Up = 256, Grainsize = 512, If = 1024, Nogroup = 2048, Detach = 8192, Strict = 16384
    };
    unsigned flags = loop ? Up : 0;
    bool nowait = false, threadset = false, transparent = false;
    int impex = 0;
    using Tokens = Vec<Token>;
    Tokens condition, final, priority, chunk, impex_expr;
    Token event{};
    String sharing;
    struct Item {
        Token var;
        StringView clause;
        String type, outside, op;
        bool last = false;
        String step;
        OmpRedItem red;
        bool registers() const { return clause == "task_reduction" || clause == "reduction"; }
        bool per_point() const { return !step.empty() || clause == "induction"; }
    };
    usize registrations = 0, reductions = 0;
    Vec<Item> items;
    struct Linear { Token var; String step; };
    Vec<Linear> linear;
    auto add_item = [&](Token var, StringView clause, String op, bool last) -> Item& {
        String id = std::to_string(items.size());
        items.push_back({var, clause, "__ftl_task_type" + id, "__ftl_task_out" + id, op, last, {}});
        return items.back();
    };
    auto append = [&](const Tokens& tokens) { out.insert(out.end(), tokens.begin(), tokens.end()); };
    auto expression = [&](Tok stop, bool list = false) {
        usize start = i;
        int parens = 0, brackets = 0;
        while (parens || brackets || (kind() != stop && !(list && kind() == Tok::Comma))) {
            Tok k = kind();
            if (k == Tok::Eof || marker(end) || marker(begin) || k == Tok::Semi || k == Tok::LBrace || k == Tok::RBrace)
                fatal(loc, "unterminated OpenMP task expression");
            parens += k == Tok::LParen ? 1 : k == Tok::RParen ? -1 : 0;
            brackets += k == Tok::LBrack ? 1 : k == Tok::RBrack ? -1 : 0;
            if (parens < 0 || brackets < 0) fatal(loc, "unbalanced OpenMP task expression");
            ++i;
        }
        if (i == start) fatal(loc, "empty OpenMP task expression");
        return Tokens(in.begin() + start, in.begin() + i);
    };
    if (graph) {
        // OpenMP 6.0 14.3 permits execution without creating a record.
        // Evaluate each clause once and retain the implicit taskgroup.
        emit("{");
        bool id=false, reset=false, test=false, nogroup=false;
        while (!marker(end)) {
            StringView key=name();
            bool* seen=key=="graph_id" ? &id : key=="graph_reset" ? &reset :
                       key=="if" ? &test : key=="nogroup" ? &nogroup : nullptr;
            if (!seen || *seen) fatal(loc,"unsupported or repeated OpenMP taskgraph clause");
            *seen=true;
            ++i;
            if (key=="nogroup") emit("int __ftl_nogroup=");
            if (key=="nogroup" && kind()!=Tok::LParen) emit("1;");
            else {
                take(Tok::LParen);
                if (key=="if" && name()=="taskgraph" && i+1<in.size() && in[i+1].kind==Tok::Colon) i+=2;
                if (key=="graph_id") emit(c_lang ? "__auto_type __ftl_graph_id=(" : "auto __ftl_graph_id=(");
                else emit(key=="nogroup" ? "!!(" : "(void)!!(");
                append(expression(Tok::RParen));
                emit(");");
                take(Tok::RParen);
                if (key=="graph_id") emit(c_lang ? omp_c_integral("__ftl_graph_id")
                    : "static_assert(std::is_integral_v<decltype(__ftl_graph_id)>,\"invalid OpenMP graph_id\");");
            }
            if (accept(Tok::Comma) && marker(end)) fatal(loc,"trailing comma in OpenMP taskgraph");
        }
        ++i;
        if (nogroup) emit("if (!__ftl_nogroup)");
        emit("GOMP_taskgroup_start();");
        body(i,false,false);
        if (nogroup) emit("if (!__ftl_nogroup)");
        emit("GOMP_taskgroup_end(); }");
        return true;
    }
    while (!marker(end)) {
        StringView c = name();
        if (c.empty()) fatal(loc, "expected OpenMP task clause");
        if (group && c != "task_reduction" && c != "allocate") fatal(loc, "unsupported OpenMP taskgroup clause");
        if (loop && c == "collapse") {
            plan.clause();
            if (accept(Tok::Comma) && marker(end)) fatal(loc, "trailing comma in OpenMP taskloop directive");
            continue;
        }
        ++i;
        if (c == "allocate" && !wait) allocation.parse(false);
        else if (c == "affinity" && !loop && !wait) deps.parse(false,true);
        else if (c == "depend" && !loop) {
            deps.parse(wait);
            flags |= Depend;
        } else if (wait) {
            if (c != "nowait" || nowait) fatal(loc, "unsupported or repeated OpenMP taskwait clause");
            nowait = true;
        } else if (c == "transparent" && !transparent) {
            transparent=true;
            impex=3;
            if (accept(Tok::LParen)) {
                if (name()==directive && i+1<in.size() && in[i+1].kind==Tok::Colon) i+=2;
                impex_expr=expression(Tok::RParen);
                take(Tok::RParen);
                impex=-1;
                if (impex_expr.size()==1 && impex_expr[0].kind==Tok::Ident) {
                    StringView val=interner().name(impex_expr[0].sym);
                    impex=val=="omp_not_impex" ? 0 : val=="omp_import" ? 1 :
                          val=="omp_export" ? 2 : val=="omp_impex" ? 3 : -1;
                }
            }
        } else if (c == "threadset" && !threadset) {
            // omp_pool permits (but does not require) free-agent threads.
            // libgomp schedules GOMP_task and GOMP_taskloop on this team.
            threadset=true;
            take(Tok::LParen);
            if (name()==directive && i+1<in.size() && in[i+1].kind==Tok::Colon) i+=2;
            if (name()!="omp_team" && name()!="omp_pool") fatal(loc,"expected omp_team or omp_pool");
            ++i;
            take(Tok::RParen);
        } else if (c == "detach" && !loop && !(flags & Detach)) {
            take(Tok::LParen);
            event = take(Tok::Ident);
            take(Tok::RParen);
            flags |= Detach;
        } else if (c == "untied" || c == "mergeable" || (loop && c == "nogroup")) {
            unsigned bit = c == "untied" ? Untied : c == "mergeable" ? Mergeable : Nogroup;
            if (flags & bit) fatal(loc, "repeated OpenMP task clause");
            flags |= bit;
        } else if (c == "shared" || c == "firstprivate" || c == "private" || c == "in_reduction"
                   || (loop && (c == "lastprivate" || c == "reduction")) || (group && c == "task_reduction")) {
            take(Tok::LParen);
            String op;
            if (c == "lastprivate") plan.lastprivate = true;
            if (c == "reduction" || c == "task_reduction" || c == "in_reduction") {
                if (c=="reduction" && name()=="default" && i+1<in.size() && in[i+1].kind==Tok::Comma) i+=2;
                op=ops.rules.identifier(i,loc,!c_lang);
                take(Tok::Colon);
            }
            do {
                Token v = take(Tok::Ident);
                bool merged = false;
                for (auto& prev : items) if (v.sym == prev.var.sym) {
                    if ((c == "lastprivate" && !prev.last && prev.clause == "firstprivate")
                        || (c == "firstprivate" && prev.clause == "lastprivate")) {
                        prev.clause = "firstprivate";
                        prev.last = merged = true;
                    } else fatal(loc, "repeated OpenMP task data item");
                }
                if (merged) continue;
                Item& item=add_item(v, c, op, c == "lastprivate");
                registrations += item.registers();
                if (!op.empty()) {
                    item.red.id="t"+std::to_string(reductions++);
                    item.red.task=true;
                    if (kind()==Tok::LBrack) ops.rules.section(item.red,i,loc);
                }
            } while (accept(Tok::Comma));
            take(Tok::RParen);
        } else if (c == "default" && sharing.empty()) {
            take(Tok::LParen);
            if (name() != "shared" && name() != "none" && name() != "firstprivate" && name() != "private")
                fatal(loc, "unsupported OpenMP task default");
            sharing = "_" + String(name());
            ++i;
            take(Tok::RParen);
        } else if (simd && (c == "simdlen" || c == "safelen")) {
            auto& len = c == "simdlen" ? lanes.length : lanes.safe;
            if (!len.empty()) fatal(loc, "repeated OpenMP SIMD length clause");
            take(Tok::LParen);
            len = lanes.argument();
        } else if (simd && (c == "aligned" || c == "nontemporal")) {
            lanes.hint(c == "aligned");
        } else if (simd && c == "order") {
            lanes.order();
        } else if (loop && c == "induction") {
            for (Token var : induction.clause()) {
                if (any_of(items,[&](const Item& x) { return x.var.sym == var.sym; }))
                    fatal(var.loc(), "conflicting OpenMP taskloop induction clauses");
                add_item(var,c,"",true);
            }
            plan.lastprivate = true;
        } else if (simd && c == "linear") {
            take(Tok::LParen);
            Tokens vars;
            do { vars.push_back(take(Tok::Ident)); } while (accept(Tok::Comma));
            String step = lanes.linear_step();
            for (Token v : vars) linear.push_back({v, step});
            plan.lastprivate = true;
        } else if (simd && c == "if") {
            take(Tok::LParen);
            lanes.parse_if(plan.read(Tok::RParen), true, true, condition, "taskloop");
        } else if (c == "if" || c == "final" || c == "priority" || (loop && (c == "grainsize" || c == "num_tasks"))) {
            Tokens& t = c == "if" ? condition : c == "final" ? final : c == "priority" ? priority : chunk;
            if (!t.empty()) fatal(loc, "repeated or incompatible OpenMP task clause");
            take(Tok::LParen);
            if (c == "if" && name() == directive && i + 1 < in.size() && in[i + 1].kind == Tok::Colon) i += 2;
            if (&t == &chunk && name() == "strict" && i + 1 < in.size() && in[i + 1].kind == Tok::Colon)
                flags |= Strict, i += 2;
            if (c == "grainsize") flags |= Grainsize;
            if (c == "priority") flags |= Priority;
            t = expression(Tok::RParen);
            take(Tok::RParen);
        } else fatal(loc, "unsupported or repeated OpenMP {} clause '{}'", directive, c);
        if (accept(Tok::Comma) && marker(end)) fatal(loc, "trailing comma in OpenMP task directive");
    }
    ++i;
    emit("{");
    allocation.prepare([&](u32 name) {
        for (const auto& v : items) if (v.var.sym==name && v.registers()) {
            // libgomp's task-reduction registration currently ignores an
            // allocator in descriptor[3]. Never silently drop a user handle.
            if (!allocation.find(name)->allocator.empty())
                fatal(v.var.loc(), "libgomp task reductions do not support an explicit allocator");
            return true;
        }
        return any_of(items,[&](const auto& v) { return v.var.sym==name && !plan.index(name)
            && (v.clause=="private" || v.clause=="firstprivate" || v.clause=="lastprivate"); });
    });
    bool proxy=impex && omp_transparent_edges(deps,items,begin,skip,loop,flags&Depend);
    if (proxy) flags|=Depend;
    if (impex<0) {
        emit(c_lang ? "__auto_type __ftl_impex=(" : "auto __ftl_impex=(");
        append(impex_expr);
        emit(");");
        emit(c_lang ? "_Static_assert(__builtin_types_compatible_p(__typeof__(__ftl_impex),omp_impex_t),"
                    : "static_assert(std::is_same_v<decltype(__ftl_impex),omp_impex_t>,");
        emit("\"expected OpenMP impex type\");");
    }
    deps.prepare();
    if (wait) {
        if (nowait && !(flags & Depend)) fatal(loc, "OpenMP taskwait nowait requires depend");
        if (!(flags & Depend)) emit("GOMP_taskwait();");
        else if (nowait) emit("GOMP_taskwait_depend_nowait(__ftl_deps);");
        else emit("GOMP_taskwait_depend(__ftl_deps);");
        deps.finish();
        emit("}");
        return true;
    }
    if (loop) plan.declare();
    if (plan.prefix && !chunk.empty())
        fatal(loc,"OpenMP grainsize and num_tasks require rectangular taskloop bounds");
    induction.declare_steps(false);
    if (simd) {
        auto find_item = [&](u32 sym) -> Item* {
            for (auto& v : items) if (v.var.sym == sym) return &v;
            return nullptr;
        };
        // A linear item starts from a firstprivate snapshot, but the
        // last logical iteration publishes its final value to the outer
        // item only if that item is shared between generated tasks.
        for (const auto& l : linear) {
            Item* v = find_item(l.var.sym);
            if (!v) v = &add_item(l.var, "shared", "", false);
            if ((v->clause != "shared" && v->clause != "firstprivate") || v->last)
                fatal(l.var.loc(), "conflicting OpenMP taskloop linear clauses");
            v->last = v->clause == "shared";
            v->clause = "linear";
            if (!plan.index(l.var.sym)) v->step = l.step;
        }
        for (const auto& d : plan.dims) {
            if (!d.decl.empty()) continue;
            Item* v = find_item(d.var.sym);
            if (!v) v = &add_item(d.var, "lastprivate", "", true);
            if (v->clause == "shared") v->last = true;
            if (v->clause == "linear" || v->clause == "firstprivate" || v->clause == "shared")
                v->clause = v->last ? "lastprivate" : "private";
            if (v->last) plan.lastprivate = true;
        }
    }
    if (flags & Detach) {
        emit(c_lang ? "_Static_assert(sizeof(omp_event_handle_t)==sizeof(void*) && __builtin_types_compatible_p(__typeof__("
                    : "static_assert(sizeof(omp_event_handle_t)==sizeof(void*) && std::is_same_v<decltype(");
        out.push_back(event);
        emit(c_lang ? "),omp_event_handle_t), \"expected OpenMP event handle\"); omp_event_handle_t __ftl_event=0;"
                    : "),omp_event_handle_t>, \"expected OpenMP event handle\"); omp_event_handle_t __ftl_event{};");
    }
    for (auto& v : items) {
        if ((flags & Detach) && v.var.sym == event.sym)
            fatal(loc, "OpenMP detach handle in data-sharing clause");
        if (plan.index(v.var.sym) && (v.clause != "private" && v.clause != "lastprivate"))
            fatal(loc, "invalid OpenMP taskloop induction variable clause");
        if (v.clause == "private" && plan.index(v.var.sym)) continue;
        Token check = v.var;
        check.sym = interner().intern(v.clause == "shared" || v.clause == "firstprivate"
            ? "__ftl.omp.referenced" : "__ftl.omp.item");
        out.push_back(check);
        out.push_back(v.var);
        emit(";");
        if (!v.op.empty()) {
            if (auto* spec=allocation.find(v.var.sym)) v.red.alignment=spec->align;
            bool sync=false;
            ops.prepare(v,i,sync);
            if (ops.local(v,simd)) omp_task_check(emit,v);
            continue;
        }
        if (v.clause == "private" || v.last || !v.step.empty() || allocation.find(v.var.sym)) {
            emit(c_lang ? "typedef __typeof__(" : "using " + v.type + " = std::remove_reference_t<decltype(");
            out.push_back(v.var);
            emit(c_lang ? ") " + v.type + ";" : ")>;");
        }
        if (!c_lang && v.clause=="firstprivate") if (auto* spec=allocation.find(v.var.sym)) {
            emit("__ftl_omp_task_alloc<"+v.type+"> "+v.type+"_alloc(__ftl_omp_address(");
            out.push_back(v.var);
            emit("),"+spec->allocator_arg()+","+spec->align_arg()+");");
        }
        if (v.last || !v.step.empty()) {
            emit((c_lang ? v.type : String("auto")) + "* " + v.outside + (c_lang ? " = &" : " = __ftl_omp_address("));
            out.push_back(v.var);
            emit(c_lang ? ";" : ");");
        }
        if (v.clause == "induction") induction.snapshot(v);
        else if (!v.step.empty()) lanes.snapshot(v.type, v.outside);
    }
    // libgomp stores one aligned chunk per thread. Its descriptor has a
    // seven-word header followed by sorted address / offset / owner triples.
    // The byte immediately after a value records lazy initialization.
    if (group || registrations) {
        if (flags & Nogroup) fatal(loc, "OpenMP taskloop reduction is incompatible with nogroup");
        flags |= Nogroup;
        emit("GOMP_taskgroup_start();");
    }
    auto registered=[](const Item& v) { return v.registers(); };
    if (registrations) {
        ops.descriptor(items,registrations,"__ftl_group",registered);
        emit("GOMP_taskgroup_reduction_register(__ftl_group);");
    }
    auto finish_group = [&]() {
        emit("GOMP_taskgroup_end();");
        if (registrations) {
            ops.combine(items,"__ftl_group","omp_get_num_threads()",registered);
            emit("GOMP_taskgroup_reduction_unregister(__ftl_group);");
        }
    };
    if (group) {
        body(i, false, false);
        finish_group();
        emit("}");
        return true;
    }

    emit(c_lang ? "_Bool __ftl_if = (" : "bool __ftl_if = (");
    if (condition.empty()) emit("1");
    else append(condition);
    emit("); unsigned __ftl_flags = " + std::to_string(flags) + ";");
    if (proxy && impex<0) emit("if (!__ftl_impex) __ftl_flags &= ~8u;");
    if (!final.empty()) {
        emit("if (");
        append(final);
        emit(") __ftl_flags |= " + std::to_string(Final) + ";");
    }
    emit("int __ftl_priority = (");
    if (priority.empty()) emit("0");
    else append(priority);
    emit(");");
    if (loop) {
        emit("if (__ftl_if) __ftl_flags |= " + std::to_string(If) + ";");
        emit(c_lang ? "__auto_type __ftl_chunk = (" : "const auto __ftl_chunk = (");
        if (chunk.empty()) emit("0");
        else append(chunk);
        emit(");");
        if (!chunk.empty()) emit("if (__ftl_chunk <= 0) __builtin_trap();");
        if (c_lang) {
            emit("__ftl_omp_u64 __ftl_b=0, __ftl_e=0;");
            omp_c_marker(out, loc, "__ftl.omp.c.taskloop");
        } else emit("__ftl_omp_run_taskloop");
        emit("(__ftl_flags, __ftl_chunk, __ftl_priority, __ftl_n, ");
    } else {
        if (c_lang) omp_c_marker(out, loc, flags & Detach ? "__ftl.omp.c.detach" : "__ftl.omp.c.task");
        else emit("__ftl_omp_run_task");
        emit("(__ftl_if, __ftl_flags,");
        emit(flags & Depend ? "__ftl_deps" : "(void**)0");
        emit(", __ftl_priority,");
        if (flags & Detach) {
            emit("(void*)&");
            out.push_back(event);
            emit(",");
        } else emit("(void*)0,");
    }
    emit("[&, __ftl_omp_task" + sharing + "_marker");
    if (reductions && !loop && !flags && !impex && sharing.empty())
        ops.readonly_inputs(items,i,skip(skip,i,0));
    if (flags & Untied) emit(", __ftl_omp_untied_marker");
    // libgomp writes the event handle into the first word of the
    // source packet before invoking its copy function.
    if (flags & Detach) emit(", __ftl_event");
    // GOMP_taskloop_ull writes its two bounds to the first 16 bytes.
    if (loop && c_lang) emit(", __ftl_b, __ftl_e");
    if (proxy && impex<0) emit(", __ftl_impex");
    allocation.capture();
    if (loop) plan.capture();
    induction.capture();
    for (const auto& v : items) {
        if (!c_lang && v.clause=="firstprivate" && allocation.find(v.var.sym))
            emit(", "+v.type+"_alloc");
        else if (v.clause == "firstprivate" || v.clause == "shared") {
            emit(v.clause == "shared" ? ", &" : ",");
            out.push_back(v.var);
        }
        if (v.last || !v.op.empty()) emit(", " + v.outside);
        if (!v.op.empty()) emit(","+v.red.count());
        if (v.red.section) emit(","+v.red.lo());
        if (v.per_point()) emit(", " + v.outside + "_base");
    }
    emit(c_lang ? "] {" : loop ? "](__ftl_omp_u64 __ftl_b, __ftl_omp_u64 __ftl_e) mutable {" : "]() mutable {");
    if (flags & Detach) {
        emit("omp_event_handle_t");
        out.push_back(event);
        emit("= __ftl_event; (void)");
        out.push_back(event);
        emit(";");
    }
    for (const auto& v : items)
        if ((v.clause == "private" || v.clause == "lastprivate") && !plan.index(v.var.sym)) {
            emit(v.type);
            out.push_back(v.var);
            emit(";");
            allocation.bind(v.var);
        } else if (v.clause=="firstprivate" && allocation.find(v.var.sym)) {
            if (!c_lang) {
                emit(v.type+"&");
                out.push_back(v.var);
                emit(" = *"+v.type+"_alloc.p;");
                continue;
            }
            String src=v.type+"_src";
            emit(v.type+"* "+src+"=&");
            out.push_back(v.var);
            emit("; "+v.type);
            out.push_back(v.var);
            emit(";");
            omp_c_marker(out,loc,"__ftl.omp.c.copy");
            emit("(");
            out.push_back(v.var);
            emit(",*"+src+");");
            allocation.bind(v.var);
        }
    if (reductions) ops.remap(items,reductions,simd);
    // The SIMD constituent (including its linear steps and any
    // unmodified if-expression) is encountered in each generated task.
    if (simd) {
        lanes.declare();
        lanes.worker_condition();
    }
    usize before = out.size();
    if (loop) plan.open_range(true);
    // A dependent dimension's bounds live inside its current outer row.
    // Publish its exit value there, even if the body ends with continue.
    bool copy_point = plan.prefix && plan.lastprivate;
    for (const auto& v : items) if (v.per_point()) {
        if (v.clause == "induction") induction.initialize(v);
        else lanes.initialize(v.var, v.type, v.outside, v.step);
        copy_point |= v.last;
    }
    if (loop) plan.open_points();
    if (simd && lanes.enabled()) {
        Tokens marks;
        if (!lanes.dynamic() && plan.transforms.empty()) lanes.mark(marks, in[i], true);
        for (const auto& v : items) if (ops.local(v,simd)) lanes.mark(marks, v.var);
        lanes.attach(before, marks);
    }
    if (copy_point) emit("do {");
    body(i, loop, lanes.concurrent);
    if (proxy && (impex&2)) {
        // Publish completion to successors only after the exporting
        // parent's child is complete. An importer does not wait here.
        if (impex<0) emit("if (__ftl_impex&2)");
        emit("GOMP_taskwait();");
    }
    if (copy_point) {
        emit("} while (0); if (__ftl_i == __ftl_n-1");
        plan.transform_last();
        emit(") {");
        if (plan.prefix) for (const auto& v : items) if (v.last && plan.index(v.var.sym))
            emit("*" + v.outside + " = " + plan.after_index(v.var.sym) + ";");
        for (const auto& v : items) if (v.last && v.per_point()) {
            if (v.clause == "induction") { induction.publish(v); continue; }
            emit("*" + v.outside + " = ");
            out.push_back(v.var);
            emit(";");
        }
        emit("}");
    }
    if (loop) plan.close();
    if (simd && reductions) {
        usize slot = 0;
        for (const auto& v : items) if (!v.op.empty()) {
            String ptr = "__ftl_remap[" + std::to_string(slot++) + "]";
            if (!ops.local(v,simd)) continue;
            String flag = "((unsigned char*)" + ptr + ")[sizeof(" + v.type + ")]";
            String dest = "*(" + v.type + "*)" + ptr;
            emit("if (!" + flag + ") {" + flag + " = 1; " + dest + " = 0;} " + dest + " += ");
            out.push_back(v.var);
            emit(";");
        }
    }
    if (plan.lastprivate) {
        emit("if (__ftl_e == __ftl_n) {");
        for (const auto& v : items) if (v.last && !v.per_point()) {
            if (plan.index(v.var.sym)) {
                if (plan.prefix) continue;
                emit("*" + v.outside + " = " + plan.after_index(v.var.sym) + ";");
            } else {
                if (c_lang) omp_c_marker(out, loc, "__ftl.omp.c.copy");
                else emit("__ftl_omp_assign");
                emit("(*" + v.outside + ",");
                out.push_back(v.var);
                emit(");");
            }
        }
        emit("}");
    }
    if (!leave.empty()) emit(leave + ":;");
    emit("});");
    deps.finish();
    if (registrations) finish_group();
    emit("}");
    return true;
}
