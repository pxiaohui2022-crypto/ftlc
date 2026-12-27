// MIT License, see LICENSE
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
}
template<class F> static void __ftl_omp_worker_owned(void* p) {
    F* f = static_cast<F*>(p);
    (*f)();
    f->~F();
}
template<class F> static void __ftl_omp_run_task(bool deferred, unsigned flags, void** deps, int priority, void* event, const F& f) {
    if constexpr (std::is_trivially_copyable_v<F>)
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
}
template<class F> static void __ftl_omp_run_taskloop(unsigned flags, unsigned long chunk, int priority,
                                                    unsigned long long n, const F& f) {
    using D = __ftl_omp_taskloop_data<F>;
    if constexpr (std::is_trivially_copyable_v<F>) {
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
        if (loop && word(k) == "simd") task.push_back(tokens[k++]);
        Vec<Token> shared;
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
            else if (!loop || c == "num_threads" || c == "proc_bind" || c == "copyin") route(team);
            else if (c == "if") {
                bool modifier = a + 3 < k && at(a + 3) == Tok::Colon;
                if (!modifier || word(a + 2) == "parallel") route(team);
                if (!modifier || word(a + 2) != "parallel") route(task);
            } else {
                route(task);
                if (c == "shared" || c == "default") route(team);
                if (c == "firstprivate" || c == "lastprivate" || c == "reduction") {
                    usize v = a + (c == "reduction" ? 4 : 2);
                    for (; v + 1 < k; v += 2)
                        if (at(v) == Tok::Ident && none_of(shared, [&](const Token& t) { return t.sym == tokens[v].sym; }))
                            shared.push_back(tokens[v]);
                }
            }
            if (at(k) == Tok::Comma && marker(++k, end)) fatal(tokens[j].loc(), "trailing comma in OpenMP combined clause");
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

// Consume one task construct. The enclosing dispatcher owns structured-block
// validation and recursive expansion of directives inside the task.
template<class Emit, class Body>
static bool omp_task_directive(const Vec<Token>& in, usize& i, u32 begin, u32 end, SrcLoc loc,
                               Vec<Token>& out, const Emit& emit, const Body& body, const String& leave) {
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
    bool loop = directive == "taskloop", wait = directive == "taskwait";
    if (!loop && !wait && directive != "task" && directive != "taskgroup" && directive != "taskyield") return false;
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

    // GOMP_TASK_FLAG_* from GCC's gomp-constants.h. The taskloop uses a
    // normalized increasing unsigned induction even for descending loops.
    enum : unsigned {
        Untied = 1, Final = 2, Mergeable = 4, Depend = 8, Priority = 16,
        Up = 256, Grainsize = 512, If = 1024, Nogroup = 2048, Detach = 8192, Strict = 16384
    };
    unsigned flags = loop ? Up : 0;
    bool nowait = false;
    using Tokens = Vec<Token>;
    Tokens condition, final, priority, chunk, simdlen, safelen, simd_condition;
    Token event{};
    Vec<Tokens> ins, outs, mutexes, sets;
    String sharing;
    struct Item {
        Token var;
        StringView clause;
        String type, outside, op;
        bool last = false;
        bool registers() const { return clause == "task_reduction" || clause == "reduction"; }
    };
    usize registrations = 0, reductions = 0;
    Vec<Item> items;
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
    while (!marker(end)) {
        StringView c = name();
        if (c.empty()) fatal(loc, "expected OpenMP task clause");
        if (group && c != "task_reduction") fatal(loc, "unsupported OpenMP taskgroup clause");
        if (loop && c == "collapse") {
            plan.clause();
            if (accept(Tok::Comma) && marker(end)) fatal(loc, "trailing comma in OpenMP taskloop directive");
            continue;
        }
        ++i;
        if (c == "depend" && !loop) {
            take(Tok::LParen);
            StringView dep = name();
            if (dep != "in" && dep != "out" && dep != "inout" && dep != "inoutset" && (wait || dep != "mutexinoutset"))
                fatal(loc, "unsupported OpenMP task dependence type");
            auto& deps = dep == "in" ? ins : dep == "inoutset" ? sets : dep == "mutexinoutset" ? mutexes : outs;
            ++i;
            take(Tok::Colon);
            do {
                Tokens item = expression(Tok::RParen, true);
                if (item.size() == 1 && item.front().kind == Tok::Ident && interner().name(item.front().sym) == "omp_all_memory") {
                    if (&deps != &outs) fatal(loc, "OpenMP omp_all_memory requires out or inout");
                    item.clear();
                }
                // libgomp identifies dependences by the first storage
                // address, including for contiguous array sections.
                for (usize k = 0; k < item.size(); ++k) {
                    if (item[k].kind != Tok::Colon) continue;
                    if (item.back().kind != Tok::RBrack || !k || k + 3 != item.size()
                        || (item[k + 1].kind != Tok::Ident && (item[k + 1].kind != Tok::IntLit || item[k + 1].ival <= 0)))
                        fatal(loc, "unsupported OpenMP task array section");
                    if (item[k - 1].kind == Tok::LBrack) {
                        item[k].kind = Tok::IntLit;
                        item[k++].ival = 0;
                    }
                    item.erase(item.begin() + k, item.end() - 1);
                    break;
                }
                deps.push_back(std::move(item));
            } while (accept(Tok::Comma));
            take(Tok::RParen);
            flags |= Depend;
        } else if (wait) {
            if (c != "nowait" || nowait) fatal(loc, "unsupported or repeated OpenMP taskwait clause");
            nowait = true;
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
                if (name() == "max" || name() == "min") op = String(name());
                else switch (kind()) {
                    case Tok::Plus: case Tok::Minus: op = "+"; break;
                    case Tok::Star: op = "*"; break;
                    case Tok::Pipe: op = "|"; break;
                    case Tok::Amp: op = "&"; break;
                    case Tok::Caret: op = "^"; break;
                    case Tok::AmpAmp: op = "&&"; break;
                    case Tok::PipePipe: op = "||"; break;
                    default: fatal(loc, "unsupported OpenMP task reduction");
                }
                ++i;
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
                String id = std::to_string(items.size());
                items.push_back({v, c, "__ftl_task_type" + id, "__ftl_task_out" + id, op, c == "lastprivate"});
                registrations += items.back().registers();
                reductions += !op.empty();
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
            auto& len = c == "simdlen" ? simdlen : safelen;
            if (!len.empty()) fatal(loc, "repeated OpenMP SIMD length clause");
            take(Tok::LParen);
            len = expression(Tok::RParen);
            take(Tok::RParen);
        } else if (simd && (c == "aligned" || c == "nontemporal")) {
            take(Tok::LParen);
            do { take(Tok::Ident); } while (accept(Tok::Comma));
            if (c == "aligned" && accept(Tok::Colon) && take(Tok::IntLit).ival <= 0)
                fatal(loc, "invalid OpenMP SIMD alignment");
            take(Tok::RParen);
        } else if (simd && c == "if" && i + 2 < in.size() && in[i + 1].kind == Tok::Ident
                   && interner().name(in[i + 1].sym) == "simd" && in[i + 2].kind == Tok::Colon) {
            if (!simd_condition.empty()) fatal(loc, "repeated OpenMP SIMD if clause");
            take(Tok::LParen);
            i += 2;
            simd_condition = expression(Tok::RParen);
            take(Tok::RParen);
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
    if (flags & Depend) {
        // GCC's extended dependence layout has a zero sentinel, counts
        // for out, mutex and in, then pointers to typed inoutset entries.
        for (usize k = 0; k < sets.size(); ++k) {
            emit("void* __ftl_set" + std::to_string(k) + "[] = {(void*)&(");
            append(sets[k]);
            emit("), (void*)5};");
        }
        bool extended = !sets.empty() || !mutexes.empty();
        emit("void* __ftl_deps[] = {");
        if (extended) emit("(void*)0,");
        emit("(void*)" + std::to_string(outs.size() + ins.size() + mutexes.size() + sets.size()) + ", (void*)" + std::to_string(outs.size()));
        if (extended) emit(", (void*)" + std::to_string(mutexes.size()) + ", (void*)" + std::to_string(ins.size()));
        for (const auto* set : {&outs, &mutexes, &ins})
            for (auto& item : *set) {
                if (item.empty()) { emit(", (void*)0"); continue; }
                emit(", (void*)&(");
                append(item);
                emit(")");
            }
        for (usize k = 0; k < sets.size(); ++k) emit(", (void*)__ftl_set" + std::to_string(k));
        emit("};");
    }
    if (wait) {
        if (nowait && !(flags & Depend)) fatal(loc, "OpenMP taskwait nowait requires depend");
        if (!(flags & Depend)) emit("GOMP_taskwait();");
        else if (nowait) emit("GOMP_taskwait_depend_nowait(__ftl_deps);");
        else emit("GOMP_taskwait_depend(__ftl_deps);");
        emit("}");
        return true;
    }
    for (const auto* len : {&simdlen, &safelen}) if (!len->empty()) {
        emit(c_lang ? "_Static_assert((" : "static_assert((");
        append(*len);
        emit(")>0, \"expected positive OpenMP SIMD length\");");
    }
    if (!simdlen.empty() && !safelen.empty()) {
        emit(c_lang ? "_Static_assert((" : "static_assert((");
        append(simdlen);
        emit(")<=(");
        append(safelen);
        emit("), \"OpenMP simdlen exceeds safelen\");");
    }
    if (loop) plan.declare();
    if (flags & Detach) {
        emit(c_lang ? "_Static_assert(sizeof(omp_event_handle_t)==sizeof(void*) && __builtin_types_compatible_p(__typeof__("
                    : "static_assert(sizeof(omp_event_handle_t)==sizeof(void*) && std::is_same_v<decltype(");
        out.push_back(event);
        emit(c_lang ? "),omp_event_handle_t), \"expected OpenMP event handle\"); omp_event_handle_t __ftl_event=0;"
                    : "),omp_event_handle_t>, \"expected OpenMP event handle\"); omp_event_handle_t __ftl_event{};");
    }
    for (const auto& v : items) {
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
        if (v.clause == "private" || v.last || !v.op.empty()) {
            emit(c_lang ? "typedef __typeof__(" : "using " + v.type + " = std::remove_reference_t<decltype(");
            out.push_back(v.var);
            emit(c_lang ? ") " + v.type + ";" : ")>;");
        }
        if (v.last || !v.op.empty()) {
            emit((c_lang ? v.type : String("auto")) + "* " + v.outside + (c_lang ? " = &" : " = __ftl_omp_address("));
            out.push_back(v.var);
            emit(c_lang ? ";" : ");");
        }
        if (!v.op.empty() && c_lang)
            emit("_Static_assert((__builtin_classify_type((" + v.type + ")0)==1 || __builtin_classify_type(("
                 + v.type + ")0)==8) && sizeof(" + v.type + ")<=8, \"expected arithmetic OpenMP task reduction\");");
        else if (!v.op.empty())
            emit("static_assert(std::is_arithmetic_v<" + v.type + "> && sizeof(" + v.type
                 + ") <= 8, \"expected arithmetic OpenMP task reduction\");");
    }
    // libgomp stores one aligned chunk per thread. Its descriptor has a
    // seven-word header followed by sorted address / offset / owner triples.
    // The byte immediately after a value records lazy initialization.
    if (group || registrations) {
        if (flags & Nogroup) fatal(loc, "OpenMP taskloop reduction is incompatible with nogroup");
        flags |= Nogroup;
        emit("GOMP_taskgroup_start();");
    }
    if (registrations) {
        emit("unsigned long __ftl_group[] = {" + std::to_string(registrations) + ", "
             + std::to_string(((registrations + 3) / 4) * 64) + ", 64, ~0UL, 0, 0, 0");
        usize slot = 0;
        for (const auto& v : items) if (v.registers())
            emit(", (unsigned long)" + v.outside + ", " + std::to_string(16 * slot++) + ", 0");
        emit("}; GOMP_taskgroup_reduction_register(__ftl_group);");
    }
    auto finish_group = [&]() {
        emit("GOMP_taskgroup_end();");
        if (registrations) {
            emit("for (int __ftl_tid=0; __ftl_tid<omp_get_num_threads(); ++__ftl_tid) {"
                 "unsigned char* __ftl_base=(unsigned char*)__ftl_group[2] + __ftl_tid*__ftl_group[1];");
            usize slot = 0;
            for (const auto& v : items) if (v.registers()) {
                String offset = std::to_string(16 * slot++);
                String dst = "*" + v.outside;
                emit("if (__ftl_base[" + offset + " + sizeof(" + v.type + ")]) {"
                     "const " + v.type + " __ftl_value = *(" + v.type + "*)(__ftl_base+" + offset + ");");
                if (v.op == "min" || v.op == "max")
                    emit("if (__ftl_value " + String(v.op == "min" ? "<" : ">") + dst + ") " + dst + " = __ftl_value;");
                else emit(dst + " = " + dst + " " + v.op + " __ftl_value;");
                emit("}");
            }
            emit("} GOMP_taskgroup_reduction_unregister(__ftl_group);");
        }
    };
    if (group) {
        body(i, false);
        finish_group();
        emit("}");
        return true;
    }

    emit(c_lang ? "_Bool __ftl_if = (" : "bool __ftl_if = (");
    if (condition.empty()) emit("1");
    else append(condition);
    emit("); unsigned __ftl_flags = " + std::to_string(flags) + ";");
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
    if (flags & Untied) emit(", __ftl_omp_untied_marker");
    // libgomp writes the event handle into the first word of the
    // source packet before invoking its copy function.
    if (flags & Detach) emit(", __ftl_event");
    // GOMP_taskloop_ull writes its two bounds to the first 16 bytes.
    if (loop && c_lang) emit(", __ftl_b, __ftl_e");
    if (loop) plan.capture();
    for (const auto& v : items) {
        if (v.clause == "firstprivate" || v.clause == "shared") {
            emit(v.clause == "shared" ? ", &" : ",");
            out.push_back(v.var);
        }
        if (v.last || !v.op.empty()) emit(", " + v.outside);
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
        }
    if (reductions) {
        emit("void* __ftl_remap[] = {");
        for (const auto& v : items) if (!v.op.empty()) emit("(void*)" + v.outside + ",");
        emit("}; GOMP_task_reduction_remap(" + std::to_string(reductions) + ", 0, __ftl_remap);");
        usize slot = 0;
        for (const auto& v : items) if (!v.op.empty()) {
            String ptr = "__ftl_remap[" + std::to_string(slot++) + "]";
            String flag = "((unsigned char*)" + ptr + ")[sizeof(" + v.type + ")]";
            if (c_lang) {
                omp_c_marker(out, loc, "__ftl.omp.c.ref");
                emit("(");
            } else emit(v.type + "&");
            out.push_back(v.var);
            emit(c_lang ? ", (" + v.type + "*)" + ptr + ");" : "= *(" + v.type + "*)" + ptr + ";");
            emit("if (!" + flag + ") {" + flag + "=1;");
            out.push_back(v.var);
            if (c_lang && (v.op == "max" || v.op == "min")) emit(omp_c_limit(v.type, v.op == "max"));
            else if (v.op == "max") emit("= std::numeric_limits<" + v.type + ">::lowest();");
            else if (v.op == "min") emit("= std::numeric_limits<" + v.type + ">::max();");
            else if (v.op == "&") emit("= ~(" + v.type + ")0;");
            else emit(v.op == "*" || v.op == "&&" ? "=1;" : "=0;");
            emit("}");
        }
    }
    if (!simd_condition.empty()) {
        emit(c_lang ? "(void)(_Bool)(" : "(void)static_cast<bool>(");
        append(simd_condition);
        emit(");");
    }
    if (loop) plan.open_range();
    body(i, loop);
    if (loop) plan.close();
    if (plan.lastprivate) {
        emit("if (__ftl_e == __ftl_n) {");
        for (const auto& v : items) if (v.last) {
            if (plan.index(v.var.sym)) {
                if (plan.prefix) fatal(loc, "unsupported nonrectangular OpenMP taskloop lastprivate index");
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
    if (registrations) finish_group();
    emit("}");
    return true;
}
