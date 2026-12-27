// MIT License, see LICENSE
// Included by native_omp.cpp. Keep expressions as tokens for normal C++
// name lookup, template substitution and constant-expression diagnostics.
template<class Emit> struct OmpSimdClauses {
    OmpLoopPlan<Emit>& loop;
    Vec<Token> length, safe, condition, aligned, nontemporal;
    Vec<Vec<Token>> alignments, steps;
    bool unmodified = false, concurrent = false, reproducible = false;

    void order() {
        if (concurrent) fatal(loop.loc, "repeated OpenMP order clause");
        concurrent = true;
        loop.take(Tok::LParen);
        if (loop.word("unconstrained") || loop.word("reproducible")) {
            reproducible = loop.word("reproducible");
            ++loop.i;
            loop.take(Tok::Colon);
        }
        if (!loop.word("concurrent")) fatal(loop.loc, "expected concurrent OpenMP order");
        ++loop.i;
        loop.take(Tok::RParen);
    }
    void apply_order() {
        if (concurrent && loop.ordered) fatal(loop.loc, "incompatible OpenMP order and ordered clauses");
        // A reproducible assignment cannot depend on chunk request timing.
        // Keep a specified chunk size, including its evaluation, if present.
        if (reproducible && loop.schedule != "static") {
            loop.schedule = "static";
            loop.nonmonotonic = false;
        }
    }

    void parse_if(Vec<Token> expr, bool parallel, bool simd, Vec<Token>& team, StringView outer = "parallel") {
        bool p = parallel, s = simd;
        if (expr.size() >= 2 && expr[1].kind == Tok::Colon && expr[0].kind == Tok::Ident) {
            StringView name = interner().name(expr[0].sym);
            p &= name == outer;
            s &= name == "simd";
            if ((!p && !s) || unmodified) fatal(loop.loc, "invalid OpenMP if modifier");
            expr.erase(expr.begin(), expr.begin()+2);
        } else unmodified = true;
        if (expr.empty() || (p && !team.empty()) || (s && !condition.empty()))
            fatal(loop.loc, "empty or repeated OpenMP if clause");
        if (p) team = expr;
        if (s) condition = std::move(expr);
    }
    Vec<Token> argument() {
        Vec<Token> expr = loop.read(Tok::RParen);
        int depth = 0;
        for (const Token& t : expr) {
            depth += nesting(t.kind);
            if (!depth && t.kind == Tok::Comma) fatal(t.loc(), "unexpected comma in OpenMP SIMD clause");
        }
        return expr;
    }
    void hint(bool align) {
        Vec<Token>& vars = align ? aligned : nontemporal;
        loop.take(Tok::LParen);
        for (;;) {
            loop.take(Tok::Ident);
            Token var = loop.in[loop.i-1];
            for (const auto& prev : vars)
                if (prev.sym == var.sym) fatal(var.loc(), "repeated variable in OpenMP SIMD hint");
            vars.push_back(var);
            if (loop.kind() != Tok::Comma) break;
            ++loop.i;
        }
        if (align && loop.kind() == Tok::Colon) {
            ++loop.i;
            alignments.push_back(argument());
        } else loop.take(Tok::RParen);
    }
    static String step_name(usize k) { return "__ftl_linear_step" + std::to_string(k); }
    String linear_step() {
        String id = step_name(steps.size());
        steps.emplace_back();
        if (loop.kind() != Tok::Colon) {
            loop.take(Tok::RParen);
            return id;
        }
        ++loop.i;
        auto modifier = [&]() {
            Tok next = loop.i+1 < loop.in.size() ? loop.in[loop.i+1].kind : Tok::Eof;
            return (loop.word("step") && next == Tok::LParen)
                || (loop.word("val") && (next == Tok::Comma || next == Tok::RParen));
        };
        if (!modifier()) {
            steps.back() = argument();
            return id;
        }
        bool val = false;
        for (;;) {
            if (!modifier()) fatal(loop.loc, "invalid OpenMP linear modifier");
            if (loop.word("step")) {
                if (!steps.back().empty()) fatal(loop.loc, "duplicate OpenMP linear step");
                loop.i += 2;
                steps.back() = argument();
            } else {
                if (val) fatal(loop.loc, "duplicate OpenMP linear modifier");
                val = true;
                ++loop.i;
            }
            if (loop.kind() != Tok::Comma) break;
            ++loop.i;
        }
        loop.take(Tok::RParen);
        return id;
    }
    void integral(const String& name, bool positive) {
        if (!lex_options.cxx) {
            loop.emit(omp_c_integral(name));
            if (positive) loop.emit("_Static_assert(" + name + " > 0, \"expected positive OpenMP SIMD length\");");
            return;
        }
        loop.emit("static_assert(std::is_integral_v<decltype(" + name + ")> || std::is_enum_v<decltype(" + name
                  + ")>, \"expected integral OpenMP SIMD expression\");");
        if (positive) loop.emit("static_assert(" + name + " > 0, \"expected positive OpenMP SIMD length\");");
    }
    void constant(const Vec<Token>& expr, const String& name) {
        if (expr.empty()) return;
        // C17 needs an integer constant expression here. A const local
        // would neither enforce that rule nor supply a usable lane count.
        if (!lex_options.cxx) {
            loop.emit("_Static_assert(__builtin_classify_type((");
            loop.copy(expr);
            loop.emit(")) == 1, \"expected integral OpenMP SIMD expression\");");
        }
        loop.emit((lex_options.cxx ? "constexpr auto " : "enum { ") + name + " = (");
        loop.copy(expr);
        loop.emit(lex_options.cxx ? ");" : ") };");
        integral(name, true);
    }
    // The SIMD constituent of a combined construct is encountered by each
    // implicit task. It can see worker-private variables and team state.
    void worker_condition() {
        loop.coalesce_partial = !loop.reversed && loop.transforms.size() == 1 && loop.transforms[0].unroll
            && loop.transforms[0].hint > 1 && loop.dims.size() == 1 && !loop.lastprivate
            && !loop.cyclic() && steps.empty() && safe.empty() && length.empty() && enabled() && !dynamic();
        if (!condition.empty()) {
            loop.emit(lex_options.cxx ? "const bool __ftl_simd_if = (" : "const _Bool __ftl_simd_if = (");
            loop.copy(condition);
            loop.emit(") ? 1 : 0;");
        }
    }
    void declare() {
        constant(length, "__ftl_simd_length");
        constant(safe, "__ftl_simd_safe");
        if (!length.empty() && !safe.empty()) {
            loop.emit(lex_options.cxx ? "static_assert" : "_Static_assert");
            loop.emit("(__ftl_simd_length <= __ftl_simd_safe, \"OpenMP simdlen exceeds safelen\");");
        }
        for (usize k = 0; k < alignments.size(); ++k)
            constant(alignments[k], "__ftl_simd_alignment" + std::to_string(k));
        for (usize k = 0; k < aligned.size(); ++k) {
            if (!lex_options.cxx) {
                loop.emit("_Static_assert(__builtin_classify_type(");
                loop.out.push_back(aligned[k]);
                loop.emit(") == 5, \"expected pointer or array in OpenMP aligned clause\");");
                continue;
            }
            String type = "__ftl_aligned" + std::to_string(k);
            loop.emit("using " + type + " = std::remove_reference_t<decltype(");
            loop.out.push_back(aligned[k]);
            loop.emit(")>; static_assert(std::is_pointer_v<" + type + "> || std::is_array_v<" + type
                      + ">, \"expected pointer or array in OpenMP aligned clause\");");
        }
        // A cache hint does not promise alignment or non-aliasing. Ordinary
        // stores remain legal for every target, including unaligned tails.
        for (usize k = 0; k < nontemporal.size(); ++k) {
            String type = "__ftl_nontemporal" + std::to_string(k);
            loop.emit(lex_options.cxx ? "using " + type + " = decltype(" : "typedef __typeof__(");
            loop.out.push_back(nontemporal[k]);
            loop.emit(lex_options.cxx ? ");" : ") " + type + ";");
        }
        for (usize k = 0; k < steps.size(); ++k) {
            loop.emit((lex_options.cxx ? "const auto " : "__auto_type ") + step_name(k) + " = (");
            if (steps[k].empty()) loop.emit("1");
            else loop.copy(steps[k]);
            loop.emit(");");
            integral(step_name(k), false);
        }
    }
    bool dynamic() const {
        if (condition.empty()) return false;
        return condition.size() != 1 || (condition[0].kind != Tok::KwTrue
            && condition[0].kind != Tok::KwFalse && condition[0].kind != Tok::IntLit);
    }
    bool enabled() const {
        return condition.empty() || dynamic() || condition[0].kind == Tok::KwTrue
            || (condition[0].kind == Tok::IntLit && condition[0].ival);
    }
    void snapshot(const String& type, const String& outside, bool teams = false) {
        if (!lex_options.cxx) loop.emit(omp_c_integral("*" + outside, true));
        else loop.emit("static_assert(std::is_integral_v<" + type + "> || std::is_pointer_v<" + type
                       + ">, \"expected pointer or integer in OpenMP linear clause\");");
        loop.emit((lex_options.cxx ? "const auto " : "__auto_type ") + outside + "_base = "
                  + (teams ? outside + "_team" : "*" + outside) + ";");
    }
    // Use the global ordinal including the task or schedule chunk offset.
    // Compute modulo 2^64 before converting to signed for negative pointer steps.
    void initialize(Token var, const String& type, const String& outside, const String& step) {
        loop.emit(type);
        loop.out.push_back(var);
        loop.emit(" = (" + type + ")(" + outside + "_base + (long long)(__ftl_i * (__ftl_omp_u64)" + step + "));");
    }
    // Attach to the generated iteration loop, not its enclosing schedule.
    void attach(usize before, const Vec<Token>& marks) const {
        usize at = loop.out.size();
        while (at > before && loop.out[at-1].kind != Tok::KwFor) --at;
        if (at > before && !marks.empty()) loop.out.insert(loop.out.begin()+at, marks.begin(), marks.end());
    }
    void mark(Vec<Token>& marks, Token var, bool calls = false) const {
        auto marker = [&](StringView name) {
            Token mark = var;
            mark.kind = Tok::Ident;
            mark.sym = interner().intern(name);
            mark.spelling = 0;
            marks.push_back(mark);
        };
        if (marks.empty()) {
            if (dynamic()) {
                marker("__ftl.omp.simd.guard");
                marker("__ftl_simd_if");
            }
            if (!length.empty() || !safe.empty()) {
                marker("__ftl.omp.simd.width");
                marker(length.empty() ? "__ftl_simd_safe" : "__ftl_simd_length");
            }
        }
        if (calls) marker("__ftl.omp.simd.calls");
        else {
            marker("__ftl.omp.simd.sum");
            marks.push_back(var);
        }
    }
};
