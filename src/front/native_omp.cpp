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
extern "C" int omp_get_num_threads();
extern "C" int omp_get_thread_num();
template<class F> static void __ftl_omp_worker(void* p) { (*static_cast<F*>(p))(); }
template<class F> static void __ftl_omp_run(unsigned n, F f) {
    GOMP_parallel((void*)&__ftl_omp_worker<F>, (void*)&f, n, 0);
}
)");
    for (usize i = base; i < in.size();) {
        if (!marker(i, begin)) {
            out.push_back(in[i++]);
            continue;
        }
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
        if (!word("parallel")) fatal(loc, "unsupported OpenMP directive (expected parallel or parallel for)");
        ++i;
        bool loop = word("for");
        if (loop) ++i;
        bool scheduled = false, cyclic = false, team = false, reduce = false;
        bool maximum = false, minimum = false;
        Token nt{}, var{};
        Vec<Token> condition;
        while (!marker(i, end)) {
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
            } else if (loop && word("schedule") && !scheduled) {
                scheduled = true;
                ++i;
                take(Tok::LParen);
                if (!word("static")) fatal(loc, "only static OpenMP scheduling is supported");
                ++i;
                if (kind() == Tok::Comma) {
                    ++i;
                    if (take(Tok::IntLit).ival != 1) fatal(loc, "only OpenMP static chunk size 1 is supported");
                    cyclic = true;
                }
            } else if (word("reduction") && !reduce) {
                reduce = true;
                ++i;
                take(Tok::LParen);
                maximum = word("max");
                minimum = word("min");
                if (maximum || minimum) ++i;
                else take(Tok::Plus);
                take(Tok::Colon);
                var = take(Tok::Ident);
            } else fatal(loc, "unsupported or repeated OpenMP clause");
            take(Tok::RParen);
        }
        ++i;
        emit("{");
        if (reduce) {
            emit("using __ftl_sum_type = decltype(");
            out.push_back(var);
            emit("); auto* __ftl_result = &");
            out.push_back(var);
            emit(";");
        }
        Token index{};
        if (loop) {
            if (!word("for")) fatal(loc, "expected canonical OpenMP for loop");
            ++i;
            take(Tok::LParen);
            usize type_at = i;
            if (word("std")) {
                ++i;
                take(Tok::ColonColon);
                if (!word("size_t")) fatal(loc, "expected std::size_t OpenMP index");
            }
            if (!word("int") && !word("size_t")) fatal(loc, "expected int or size_t OpenMP index");
            ++i;
            emit("using __ftl_index = ");
            out.insert(out.end(), in.begin() + type_at, in.begin() + i);
            emit(";");
            index = take(Tok::Ident);
            take(Tok::Assign);
            Token lo = scalar();
            take(Tok::Semi);
            if (take(Tok::Ident).sym != index.sym) fatal(loc, "expected the OpenMP loop index");
            bool inclusive = kind() == Tok::Le;
            take(inclusive ? Tok::Le : Tok::Lt);
            Token hi = scalar();
            take(Tok::Semi);
            bool prefix = kind() == Tok::PlusPlus;
            if (prefix) ++i;
            if (take(Tok::Ident).sym != index.sym) fatal(loc, "expected the OpenMP loop index");
            if (!prefix) take(Tok::PlusPlus);
            take(Tok::RParen);
            emit("const __ftl_index __ftl_lo{");
            out.push_back(lo);
            emit("}; const __ftl_index __ftl_hi{");
            out.push_back(hi);
            emit("}; const unsigned long long __ftl_n = __ftl_hi");
            emit(inclusive ? ">=" : ">");
            emit("__ftl_lo ? (unsigned long long)__ftl_hi - (unsigned long long)__ftl_lo");
            emit(inclusive ? "+ 1 : 0;" : ": 0;");
        }
        emit("__ftl_omp_run(");
        if (!condition.empty()) {
            emit("(");
            out.insert(out.end(), condition.begin(), condition.end());
            emit(") ?");
        }
        if (team) out.push_back(nt);
        else emit("0");
        if (!condition.empty()) emit(": 1");
        emit(", [&]() {");
        if (reduce) {
            emit("__ftl_sum_type");
            out.push_back(var);
            if (maximum) emit("= std::numeric_limits<__ftl_sum_type>::lowest();");
            else if (minimum) emit("= std::numeric_limits<__ftl_sum_type>::max();");
            else emit("{};");
        }
        if (loop) {
            emit("unsigned long long __ftl_tid = omp_get_thread_num(), __ftl_nt = omp_get_num_threads();");
            if (cyclic) {
                emit(R"(
for (unsigned long long __ftl_i = __ftl_tid; __ftl_i < __ftl_n;
     __ftl_i = __ftl_n - __ftl_i > __ftl_nt ? __ftl_i + __ftl_nt : __ftl_n) {
)");
            } else {
                emit(R"(
unsigned long long __ftl_q = __ftl_n / __ftl_nt, __ftl_r = __ftl_n % __ftl_nt;
unsigned long long __ftl_b = __ftl_tid * __ftl_q + (__ftl_tid < __ftl_r ? __ftl_tid : __ftl_r);
unsigned long long __ftl_e = __ftl_b + __ftl_q + (__ftl_tid < __ftl_r);
for (unsigned long long __ftl_i = __ftl_b; __ftl_i < __ftl_e; ++__ftl_i) {
)");
            }
            emit("__ftl_index");
            out.push_back(index);
            emit("= (__ftl_index)(__ftl_lo + __ftl_i);");
        }
        if (kind() != Tok::LBrace) fatal(loc, "expected a braced OpenMP body");
        int depth = 0;
        do {
            if (kind() == Tok::Eof || marker(i, begin) || word("return") || word("goto") || word("break")
                || word("throw") || word("co_return"))
                fatal(loc, "unsupported control flow or nested directive in OpenMP block");
            depth += kind() == Tok::LBrace ? 1 : kind() == Tok::RBrace ? -1 : 0;
            out.push_back(in[i++]);
        } while (depth);
        if (loop) emit("}");
        if (reduce) {
            emit("GOMP_atomic_start();");
            if (maximum || minimum) {
                emit("if (");
                out.push_back(var);
                emit(maximum ? "> *__ftl_result)" : "< *__ftl_result)");
                emit("*__ftl_result =");
            } else emit("*__ftl_result +=");
            out.push_back(var);
            emit("; GOMP_atomic_end();");
        }
        emit("}); }");
    }
    lx.tokens.swap(out);
}
