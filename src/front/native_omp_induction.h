// MIT License, see LICENSE
// Implicit OpenMP induction operations. Integral exponentiation must not
// round through double. Unsigned arithmetic retains the low bits even for
// negative inputs and large ordinals.
template<class Emit> static void omp_induction_runtime(Emit& emit, bool c) {
    emit(R"(
static inline __ftl_omp_u64 __ftl_omp_powu(__ftl_omp_u64 x, __ftl_omp_u64 n) {
    __ftl_omp_u64 r = 1;
    while (n) {
        if (n & 1) r *= x;
        n >>= 1;
        x *= x;
    }
    return r;
}
)");
    if (!c) emit(R"(
template<bool Product,class T,class S> static T __ftl_omp_induct(T v,S step,__ftl_omp_u64 n) {
    static_assert(std::is_arithmetic_v<T> && std::is_arithmetic_v<S>, "expected arithmetic OpenMP induction");
    if constexpr (std::is_integral_v<T> && std::is_integral_v<S>) {
        if constexpr (Product) return (T)((__ftl_omp_u64)v * __ftl_omp_powu(step,n));
        else return (T)((__ftl_omp_u64)v + (__ftl_omp_u64)step * n);
    } else {
        if constexpr (Product) return (T)(v * __builtin_pow((double)step,(double)n));
        else return (T)(v + step * (long long)n);
    }
}
)");
}

#include "front/native_omp_declare_induction.h"

template<class Emit> struct OmpInductions {
    OmpLoopPlan<Emit>& p;
    const Vec<OmpInductionDecl>* definitions = nullptr;
    struct Clause {
        Vec<Token> vars, step;
        Vec<usize> candidates;
        String name;
        bool strict = false, product = false;
    };
    Vec<Clause> clauses;
    const Vec<Token>& clause() {
        p.take(Tok::LParen);
        Clause c;
        c.name = "__ftl_istep" + std::to_string(clauses.size());
        bool policy = false;
        for (;;) {
            if (c.step.empty() && p.word("step")) {
                ++p.i;
                p.take(Tok::LParen);
                c.step = p.read(Tok::RParen);
                p.check_expr(c.step,false);
            } else if (!policy && (p.word("strict") || p.word("relaxed"))) {
                policy = true;
                c.strict = p.word("strict");
                ++p.i;
            } else break;
            p.take(Tok::Comma);
        }
        if (c.step.empty()) fatal(p.loc, "missing OpenMP induction step");
        c.product = p.kind() == Tok::Star;
        if (!c.product && p.kind() != Tok::Plus) {
            if (definitions && p.kind() == Tok::Ident) {
                for (usize k = 0; k < definitions->size(); ++k) {
                    const auto& d = (*definitions)[k];
                    if (p.i < d.end && d.id == p.in[p.i].sym) c.candidates.push_back(k);
                }
            }
            if (c.candidates.empty()) fatal(p.loc, "unknown OpenMP induction identifier");
        }
        ++p.i;
        p.take(Tok::Colon);
        for (;;) {
            if (p.kind() != Tok::Ident) fatal(p.loc, "expected an OpenMP induction variable");
            c.vars.push_back(p.in[p.i++]);
            if (p.kind() != Tok::Comma) break;
            ++p.i;
        }
        p.take(Tok::RParen);
        clauses.push_back(std::move(c));
        return clauses.back().vars;
    }
    const Clause& find(u32 sym) const {
        for (const auto& c : clauses)
            for (const auto& v : c.vars) if (v.sym == sym) return c;
        fatal(p.loc, "unknown OpenMP induction variable");
    }
    void declare_steps(bool scan) {
        for (const auto& c : clauses) {
            if (p.prefix || scan) fatal(p.loc, "unsupported non-rectangular or scan loop with OpenMP induction");
            p.emit((lex_options.cxx ? "const auto " : "__auto_type ") + c.name + " = (");
            p.copy(c.step);
            p.emit(");");
        }
    }
    void capture() {
        for (const auto& c : clauses) p.emit(", " + c.name);
    }
    template<class Item> void snapshot(const Item& v, bool teams = false) {
        const auto& c = find(v.var.sym);
        if (!c.candidates.empty()) {
            String match = lex_options.cxx ? "void" : "0";
            for (usize k : c.candidates) {
                const auto& d = (*definitions)[k];
                if (lex_options.cxx)
                    match = "std::conditional_t<std::is_same_v<" + v.type + "," + d.name + "::T> && "
                        "std::is_same_v<std::remove_cv_t<decltype(" + c.name + ")>," + d.name + "::S>,"
                        + d.name + "," + match + ">";
                else match += " || " + d.c_match(v.type,c.name);
            }
            if (lex_options.cxx)
                p.emit("using " + v.type + "_policy = " + match + "; static_assert(!std::is_same_v<"
                       + v.type + "_policy,void>,\"no matching OpenMP induction\");");
            else p.emit("_Static_assert(" + match + ",\"no matching OpenMP induction\");");
        } else if (!lex_options.cxx) for (String x : {"*" + v.outside,c.name}) {
            String kind = "__builtin_classify_type(" + x + ")";
            p.emit("_Static_assert(" + kind + "==1 || " + kind + "==8, \"expected arithmetic OpenMP induction\");");
        }
        p.emit((lex_options.cxx ? "const auto " : "__auto_type ") + v.outside + "_base = "
               + (teams ? v.outside + "_team" : "*" + v.outside) + ";");
    }
    template<class Item> void initialize(const Item& v) {
        const auto& c = find(v.var.sym);
        String base = v.outside + "_base";
        p.emit(v.type);
        p.out.push_back(v.var);
        if (!c.candidates.empty()) {
            if (lex_options.cxx)
                p.emit(" = " + v.type + "_policy::value(" + base + "," + c.name + ",__ftl_i);");
            else {
                p.emit(" = " + base + "; if (__ftl_i) {");
                apply_c(v,c,true);
                p.emit("}");
            }
        } else if (lex_options.cxx)
            p.emit(String(" = __ftl_omp_induct<") + (c.product ? "true" : "false") + ">(" + base + "," + c.name + ",__ftl_i);");
        else {
            String integer = c.product ? "* __ftl_omp_powu(" + c.name + ",__ftl_i)"
                                       : "+ (__ftl_omp_u64)" + c.name + " * __ftl_i";
            String real = c.product ? "* __builtin_pow((double)" + c.name + ",(double)__ftl_i)"
                                    : "+ " + c.name + " * (long long)__ftl_i";
            p.emit(" = (" + v.type + ")__builtin_choose_expr(__builtin_classify_type(" + base + ")==1 && "
                   "__builtin_classify_type(" + c.name + ")==1, (__ftl_omp_u64)" + base + integer + "," + base + real + ");");
        }
        if (c.strict) {
            p.emit(v.type + " " + v.outside + "_start = ");
            p.out.push_back(v.var);
            p.emit(";");
        }
    }
    template<class Item> void apply_c(const Item& v, const Clause& c, bool collect) {
        for (usize k = c.candidates.size(); k--;) {
            const auto& d = (*definitions)[c.candidates[k]];
            p.emit("if (" + d.c_match(v.type,c.name) + ") { " + d.name + "_t* __ftl_dst = (" + d.name + "_t*)&");
            if (collect) p.out.push_back(v.var);
            else p.emit(v.outside + "_start");
            p.emit("; " + d.name + "_t omp_var = *__ftl_dst; " + d.name
                   + "_s omp_step = *(const " + d.name + "_s*)&" + c.name + ";");
            if (collect) {
                p.emit("const __ftl_omp_u64 omp_idx=__ftl_i; (void)omp_idx; omp_step = (");
                p.copy(d.collector);
                p.emit(");");
            }
            p.copy(d.inductor);
            p.emit("; *__ftl_dst = omp_var; }");
            if (k) p.emit("else");
        }
    }
    // Strict publishes one application of the inductor to the entry
    // value of the last iteration. Relaxed publishes the body's result.
    template<class Item> void publish(const Item& v) {
        const auto& c = find(v.var.sym);
        if (c.strict && !c.candidates.empty()) {
            if (lex_options.cxx) p.emit(v.type + "_policy::advance(" + v.outside + "_start," + c.name + ");");
            else apply_c(v,c,false);
            p.emit("*" + v.outside + " = " + v.outside + "_start;");
            return;
        }
        p.emit("*" + v.outside + " = ");
        if (c.strict) p.emit(v.outside + "_start" + (c.product ? " * " : " + ") + c.name);
        else p.out.push_back(v.var);
        p.emit(";");
    }
};
