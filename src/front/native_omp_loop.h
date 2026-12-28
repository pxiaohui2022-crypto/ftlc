// MIT License, see LICENSE
// Included by native_omp.cpp after RawLexer. Each worksharing loop is a
// contiguous range of logical iteration numbers, independent of its indices.

template<class Emit> static void omp_loop_runtime(Emit& emit) {
    emit(R"(
using __ftl_omp_u64 = unsigned long long;
extern "C" void GOMP_loop_end_nowait() noexcept;
template<class T> static auto __ftl_omp_begin(T& r) {
    if constexpr (std::is_array_v<T>) return r + 0;
    else if constexpr (requires { r.begin(); r.end(); }) return r.begin();
    else return begin(r);
}
template<class T> static auto __ftl_omp_end(T& r) {
    if constexpr (std::is_array_v<T>) return r + sizeof(r)/sizeof(r[0]);
    else if constexpr (requires { r.begin(); r.end(); }) return r.end();
    else return end(r);
}
template<bool local_pointer = false, class T, class U>
static __ftl_omp_u64 __ftl_omp_distance(const T& low, const U& high, __ftl_omp_u64 elements = 0) {
    if constexpr (std::is_integral_v<T> && std::is_integral_v<U>) {
        using C = decltype(low + high);
        return (__ftl_omp_u64)(C)high - (__ftl_omp_u64)(C)low;
    } else if constexpr (local_pointer && std::is_pointer_v<T>) return elements;
    else return (__ftl_omp_u64)(high - low);
}
)");
    for (String prefix : {String("GOMP_loop_ull_"), String("GOMP_loop_ull_ordered_")}) {
        for (String name : {String("static"), String("dynamic"), String("guided"), String("runtime")}) {
            String call = "extern \"C\" bool " + prefix + name;
            emit(call + "_start(bool, __ftl_omp_u64, __ftl_omp_u64, __ftl_omp_u64,"
                 + (name == "runtime" ? "" : "__ftl_omp_u64,") + "__ftl_omp_u64*, __ftl_omp_u64*) noexcept;");
            emit(call + "_next(__ftl_omp_u64*, __ftl_omp_u64*) noexcept;");
        }
    }
}

template<class Emit> struct OmpLoopPlan {
    const Vec<Token>& in;
    Vec<Token>& out;
    usize& i;
    SrcLoc loc;
    u32 begin, end;
    Emit& emit;
    bool serial = false, lastprivate = false, ordered = false;
    bool scheduled = false, nonmonotonic = false, distributed = false;
    String schedule = "static";
    Vec<Token> chunk;
    Vec<Token> ordered_arg;
    usize doacross = 0;
    usize collapse = 0, braces = 0, prefix = 0;
    usize collapsed() const { return collapse ? collapse : 1; }
    struct Dimension {
        Token var;
        String type, lo, hi, step, count;
        Vec<Token> decl, lower, upper, stride, range;
        bool down = false, closed = false, unequal = false, subtract = false, empty_only = false;
        u32 parent = 0;
        i64 low_slope = 0, high_slope = 0;
    };
    Vec<Dimension> dims;
#include "front/native_omp_nest.h"
#include "front/native_omp_transform.h"
#include "front/native_omp_fuse.h"
#include "front/native_omp_range.h"

    Tok kind() const { return i < in.size() ? in[i].kind : Tok::Eof; }
    bool word(StringView name) const {
        if (kind() == Tok::Ident) return interner().name(in[i].sym) == name;
        return kind() >= Tok::KwInt && kind() <= Tok::KwNoexcept && keyword_text(kind()) == name;
    }
    void take(Tok k) {
        if (kind() != k) fatal(loc, "expected canonical OpenMP loop or clause");
        ++i;
    }
    void copy(const Vec<Token>& tokens) { out.insert(out.end(), tokens.begin(), tokens.end()); }
    bool index(u32 sym) const {
        for (const Dimension& d : dims) if (d.var.sym == sym) return true;
        return false;
    }
    static bool is_var(const Token& tok, const Token& var) { return tok.kind == Tok::Ident && tok.sym == var.sym; }
    // Keep original expression tokens and their source locations. Delimiters
    // in a nested call or subscript are not loop-header separators.
    Vec<Token> read(Tok stop) {
        usize start = i;
        int paren = 0, bracket = 0;
        while (paren || bracket || kind() != stop) {
            Tok t = kind();
            if (t == Tok::Eof || t == Tok::Semi || t == Tok::LBrace || t == Tok::RBrace
                || (t == Tok::Ident && (in[i].sym == begin || in[i].sym == end)))
                fatal(loc, "unterminated OpenMP loop expression");
            paren += int(t == Tok::LParen) - int(t == Tok::RParen);
            bracket += int(t == Tok::LBrack) - int(t == Tok::RBrack);
            if (paren < 0 || bracket < 0) fatal(loc, "unbalanced OpenMP loop expression");
            ++i;
        }
        if (i == start) fatal(loc, "empty OpenMP loop expression");
        ++i;
        return Vec<Token>(in.begin() + start, in.begin() + i - 1);
    }
    static void unwrap(Vec<Token>& tokens) {
        while (tokens.size() >= 2 && tokens.front().kind == Tok::LParen && tokens.back().kind == Tok::RParen) {
            int depth = 0;
            for (usize k = 0; k + 1 < tokens.size(); ++k) {
                depth += nesting(tokens[k].kind);
                if (!depth) return;
            }
            tokens = Vec<Token>(tokens.begin() + 1, tokens.end() - 1);
        }
    }
    // An affine bound can use one outer index as v, a*v or v*a, with
    // an optional invariant offset. It cannot call f(v) or use v twice.
    static bool affine(const Vec<Token>& expr, usize first, usize last, usize var, i64& slope, bool offset = true) {
        while (expr[first].kind == Tok::LParen && expr[last-1].kind == Tok::RParen) {
            int depth = 0;
            usize k = first;
            do { depth += nesting(expr[k++].kind); } while (depth && k < last);
            if (k != last) break;
            ++first;
            --last;
        }
        if (first == var && last == var+1) { slope = 1; return true; }
        int depth = 0;
        usize sum = last, end_of_term = last, product = last;
        for (usize k = first; k < last; ++k) {
            Tok t = expr[k].kind;
            depth += nesting(t);
            if (depth) continue;
            if (t == Tok::Plus || t == Tok::Minus) {
                if (k == first || expr[k-1].kind == Tok::Star || expr[k-1].kind == Tok::Plus
                    || expr[k-1].kind == Tok::Minus) continue;
                if (k < var) sum = k;
                else if (end_of_term == last) end_of_term = k;
            } else if (t == Tok::Star) product = k;
            else if (t == Tok::Slash || t == Tok::Percent || t == Tok::Amp || t == Tok::Pipe
                     || t == Tok::Caret || t == Tok::Shl || t == Tok::Shr || t == Tok::Question) return false;
        }
        if (sum != last || end_of_term != last) {
            if (!offset) return false;
            // Additional invariant terms before or after the index do not
            // alter its coefficient. Keep the expression itself in source order.
            if (!affine(expr, sum == last ? first : sum+1, end_of_term, var, slope, false)) return false;
            if (sum != last && expr[sum].kind == Tok::Minus && slope != INT64_MIN) slope = -slope;
            return true;
        }
        if (product != last) {
            bool left = var == first && product == first+1;
            if (!left && !(var == product+1 && last == var+1)) return false;
            const auto& factor = expr[left ? last-1 : first];
            slope = last-first == 3 && factor.kind == Tok::IntLit && factor.ival >= 0 && factor.ival <= INT32_MAX
                ? factor.ival : INT64_MIN;
            return true;
        }
        if (expr[first].kind != Tok::Minus || var != first+1 || last != var+1) return false;
        slope = -1;
        return true;
    }
    static u64 known_stride(const Dimension& d) {
        if (d.stride.empty()) return 1;
        if (d.stride.size() != 1 && !(d.stride.size() == 2 && d.stride[0].kind == Tok::Minus)) return 0;
        return d.stride.back().kind == Tok::IntLit ? u64(d.stride.back().ival) : 0;
    }
    void check_affine_step(const Dimension& d) const {
        if (!d.parent || d.low_slope == INT64_MIN || d.high_slope == INT64_MIN) return;
        u64 inner = known_stride(d);
        if (inner <= 1) return;
        for (const auto& outer : dims) if (outer.var.sym == d.parent) {
            u64 a = known_stride(outer), b = inner;
            if (!a) return;
            // OpenMP requires the change in width between rows to be
            // divisible by the inner step. Cancel the gcd before multiplying.
            while (b) { u64 r = a % b; a = b; b = r; }
            i64 slope = d.high_slope - d.low_slope;
            if (u64(slope < 0 ? -slope : slope) % (inner/a))
                fatal(loc, "invalid OpenMP non-rectangular loop step");
        }
    }
    void check_expr(const Vec<Token>& tokens, bool condition, Dimension* dim = nullptr, bool bound = false) const {
        if (tokens.empty()) fatal(loc, "expected an OpenMP loop expression");
        int depth = 0;
        bool cast = false, dependent = false;
        // A direct construction of the declared iterator type can contain
        // template delimiters. They are not chained relational operators.
        usize constructor = 0;
        if (condition && lex_options.cxx && dim && !dim->decl.empty() && dim->decl.size() < tokens.size()
            && tokens[dim->decl.size()].kind == Tok::LParen) {
            constructor = dim->decl.size();
            for (usize j = 0; j < constructor; ++j) {
                const Token& a = dim->decl[j];
                const Token& b = tokens[j];
                if (a.kind != b.kind || (a.kind == Tok::Ident && a.sym != b.sym)
                    || (a.kind == Tok::IntLit && a.ival != b.ival)) constructor = 0;
            }
        }
        for (usize k = 0; k < tokens.size(); ++k) {
            if (k < constructor) continue;
            const Token& t = tokens[k];
            Tok op = t.kind;
            if (is_assign_or_incdec(op) || op == Tok::KwReturn || op == Tok::KwGoto
                || (op == Tok::Ident && t.sym == S_throw))
                fatal(loc, "invalid OpenMP loop expression");
            if (dim && op == Tok::Ident && (t.sym == dim->var.sym || index(t.sym))
                && (!k || (tokens[k-1].kind != Tok::Dot && tokens[k-1].kind != Tok::Arrow
                           && tokens[k-1].kind != Tok::ColonColon))) {
                if (!bound || t.sym == dim->var.sym) fatal(loc, "expected loop-invariant OpenMP expression");
                if (dependent || (dim->parent && dim->parent != t.sym)
                    || !affine(tokens, 0, tokens.size(), k, condition ? dim->high_slope : dim->low_slope))
                    fatal(loc, "expected an affine OpenMP bound on one outer index");
                dependent = true;
                dim->parent = t.sym;
            }
            if (!depth && op == Tok::Comma) fatal(loc, "expected canonical OpenMP loop expression");
            if (!depth && condition) {
                if (op == Tok::Lt && !cast && k && tokens[k-1].kind == Tok::Ident
                    && tokens[k-1].sym == S_static_cast) cast = true;
                else if (op == Tok::Gt && cast) cast = false;
                else if (op == Tok::AmpAmp || op == Tok::PipePipe || op == Tok::EqEq || op == Tok::Ne
                         || op == Tok::Question || (op == Tok::Amp && k != 0) || op == Tok::Pipe || op == Tok::Caret
                         || op == Tok::Le || op == Tok::Ge || op == Tok::Lt || op == Tok::Gt)
                    fatal(loc, "expected canonical OpenMP loop condition");
            }
            depth += nesting(op);
        }
        if (cast || depth) fatal(loc, "unbalanced OpenMP loop expression");
    }
    bool clause(const OmpDirectiveNames* names=nullptr) {
        using DN=OmpDirectiveNames;
        if (word("ordered")) {
            if (ordered) fatal(loc, "repeated OpenMP ordered clause");
            ordered = true;
            ++i;
            if (kind() == Tok::LParen) {
                ++i;
                if (names) names->read(DN::For);
                ordered_arg = read(Tok::RParen);
                unwrap(ordered_arg);
                if (ordered_arg.empty()) fatal(loc, "missing OpenMP ordered depth");
            }
            return true;
        }
        if (word("collapse")) {
            if (collapse) fatal(loc, "repeated OpenMP collapse clause");
            ++i;
            take(Tok::LParen);
            if (names) names->read(DN::Distribute|DN::For|DN::Loop|DN::Simd);
            auto n = read(Tok::RParen);
            collapse = literal_count(n);
            return true;
        }
        if (!word("schedule")) return false;
        if (scheduled) fatal(loc, "repeated OpenMP schedule clause");
        scheduled = true;
        ++i;
        take(Tok::LParen);
        // simd is also a pre-existing schedule modifier, even without an
        // explicit simd constituent on the combined directive.
        if (names && !word("simd")) names->read(DN::For);
        bool simd = false, monotonic = false;
        while (word("monotonic") || word("nonmonotonic") || word("simd")) {
            if (word("simd") && !simd) simd = true;
            else if (!word("simd") && !monotonic && !nonmonotonic) {
                nonmonotonic = word("nonmonotonic");
                monotonic = !nonmonotonic;
            } else fatal(loc, "repeated OpenMP schedule modifier");
            ++i;
            if (kind() != Tok::Comma) break;
            ++i;
        }
        if (simd || monotonic || nonmonotonic) take(Tok::Colon);
        if (word("dynamic")) schedule = "dynamic";
        else if (word("guided")) schedule = "guided";
        else if (word("runtime")) schedule = "runtime";
        else if (word("auto")) schedule = "auto";
        else if (!word("static")) fatal(loc, "unsupported OpenMP schedule");
        ++i;
        if (kind() == Tok::Comma) {
            if (schedule == "runtime" || schedule == "auto")
                fatal(loc, "OpenMP runtime and auto schedules do not take a chunk");
            ++i;
            chunk = read(Tok::RParen);
            unwrap(chunk);
            check_expr(chunk, false);
            if ((chunk.size() == 1 && chunk[0].kind == Tok::IntLit && !chunk[0].ival)
                || (chunk.size() == 2 && chunk[0].kind == Tok::Minus && chunk[1].kind == Tok::IntLit))
                fatal(loc, "expected positive OpenMP chunk size");
        } else take(Tok::RParen);
        return true;
    }
    void parse_dimension(usize first_axis = 0) {
        take(Tok::KwFor);
        take(Tok::LParen);
        Dimension d{};
        String id = std::to_string(first_axis + dims.size());
        d.type = "__ftl_index" + id;
        d.lo = "__ftl_lo" + id;
        d.hi = "__ftl_hi" + id;
        d.step = "__ftl_step" + id;
        d.count = "__ftl_count" + id;
        if (lex_options.cxx && read_range(d,id)) {
            dims.push_back(std::move(d));
            return;
        }
        d.decl = read(Tok::Assign);
        d.var = d.decl.back();
        d.decl.pop_back();
        if (d.var.kind != Tok::Ident || index(d.var.sym))
            fatal(loc, "expected distinct OpenMP loop indices");
        d.lower = read(Tok::Semi);
        check_expr(d.lower, false, &d, true);
        Vec<Token> test = read(Tok::Semi);
        unwrap(test);
        if (test.size() < 3) fatal(loc, "expected canonical OpenMP loop condition");
        bool reversed = !is_var(test.front(), d.var);
        if (reversed && !is_var(test.back(), d.var)) fatal(loc, "expected the OpenMP loop index");
        Tok cmp = test[reversed ? test.size()-2 : 1].kind;
        if (cmp != Tok::Lt && cmp != Tok::Le && cmp != Tok::Gt && cmp != Tok::Ge && cmp != Tok::Ne)
            fatal(loc, "expected canonical OpenMP loop condition");
        d.closed = cmp == Tok::Le || cmp == Tok::Ge;
        d.down = (cmp == Tok::Gt || cmp == Tok::Ge) != reversed;
        d.unequal = cmp == Tok::Ne;
        d.upper = reversed ? Vec<Token>(test.begin(), test.end()-2) : Vec<Token>(test.begin()+2, test.end());
        check_expr(d.upper, true, &d, true);
        auto inc = read(Tok::RParen);
        unwrap(inc);
        auto is = [&](usize k) { return k < inc.size() && is_var(inc[k], d.var); };
        if (inc.size() == 2 && (is(0) || is(1))) {
            Tok op = inc[is(0) ? 1 : 0].kind;
            if (op != Tok::PlusPlus && op != Tok::MinusMinus) fatal(loc, "invalid OpenMP loop increment");
            d.subtract = op == Tok::MinusMinus;
        } else {
            if (inc.size() < 3 || !is(0)) fatal(loc, "expected canonical OpenMP loop increment");
            Tok op = inc[1].kind;
            d.stride = Vec<Token>(inc.begin()+2, inc.end());
            if (op == Tok::Assign) {
                unwrap(d.stride);
                auto& s = d.stride;
                if (s.size() < 3) fatal(loc, "expected canonical OpenMP loop increment");
                int depth = 0;
                usize pos = s.size();
                bool tail = false;
                for (usize k = 0; k < s.size(); ++k) {
                    Tok t = s[k].kind;
                    depth += nesting(t);
                    if (depth) continue;
                    if (is_var(s[k], d.var)) {
                        if (pos != s.size() || (k && s[k-1].kind != Tok::Plus)
                            || (k+1 < s.size() && s[k+1].kind != Tok::Plus && s[k+1].kind != Tok::Minus))
                            fatal(loc, "expected canonical OpenMP loop increment");
                        pos = k;
                    }
                    if (k > 2 && (t == Tok::Plus || t == Tok::Minus)) tail = true;
                    if (t == Tok::Shl || t == Tok::Shr || t == Tok::Amp || t == Tok::Pipe || t == Tok::Caret
                        || t == Tok::Question || (t >= Tok::Lt && t <= Tok::PipePipe))
                        fatal(loc, "expected canonical OpenMP loop increment");
                }
                if (pos == s.size()) fatal(loc, "expected the OpenMP loop index in increment");
                if (pos) s.erase(s.begin() + pos-1, s.begin() + pos+1);
                else {
                    // Preserve signs in i = i - a + b. A single subtraction
                    // retains its original unsigned magnitude.
                    d.subtract = s[1].kind == Tok::Minus && !tail;
                    s = Vec<Token>(s.begin() + (!d.subtract && s[1].kind == Tok::Minus ? 1 : 2), s.end());
                }
            } else if (op == Tok::MinusEq) d.subtract = true;
            else if (op != Tok::PlusEq) fatal(loc, "expected canonical OpenMP loop increment");
            unwrap(d.stride);
            check_expr(d.stride, false, &d);
        }
        bool negative = d.stride.size() == 2 && d.stride[0].kind == Tok::Minus;
        if (d.stride.empty() || (d.stride.size() == (negative ? 2u : 1u) && d.stride.back().kind == Tok::IntLit)) {
            i64 magnitude = d.stride.empty() ? 1 : d.stride.back().ival;
            if (d.unequal) d.down = d.subtract != negative;
            if (!magnitude || (d.unequal && magnitude != 1))
                fatal(loc, "expected a positive OpenMP step in the direction of the condition");
            // A statically empty dimension has no increment to execute.
            // Require the original comparison to prove that case below.
            d.empty_only = (d.subtract != negative) != d.down;
            if (d.unequal) d.stride.clear();
        }
        check_affine_step(d);
        if (d.parent) prefix = dims.size();
        dims.push_back(std::move(d));
    }

    static String distance(const String& low, const String& high) {
        // Subtract pointers in their enclosing scope, before losing the
        // runtime element size of a pointer to a variably sized array.
        String ptr = "(__ftl_omp_u64)(" + high + " - " + low + ")";
        if (lex_options.cxx)
            return "__ftl_omp_distance<true>(" + low + "," + high + ",std::is_pointer_v<decltype("
                + low + ")> ? " + ptr + " : 0)";
        // For integers, convert both bounds to the comparison type before
        // unsigned subtraction so that a signed difference cannot overflow.
        String convert = "(__ftl_omp_u64)(__typeof__(1 ? " + low + " : " + high + "))";
        return "__builtin_choose_expr(__builtin_classify_type(" + low + ")==5," + ptr
            + ", (" + convert + high + " - " + convert + low + "))";
    }
    void emit_dimension(const Dimension& d) {
        if (!d.range.empty()) return emit_range(d);
        bool deduce = any_of(d.decl, [](const Token& t) { return t.kind == Tok::KwAuto; });
        bool c = !lex_options.cxx;
        if (c) {
            if (deduce) fatal(loc, "unsupported C OpenMP auto index");
            emit("typedef");
            if (d.decl.empty()) {
                emit("__typeof__(");
                out.push_back(d.var);
                emit(")");
            } else copy(d.decl);
            emit(d.type + "; const " + d.type);
        } else if (deduce) copy(d.decl);
        else {
            emit("using " + d.type + " = ");
            if (d.decl.empty()) {
                emit("decltype(");
                out.push_back(d.var);
                emit(")");
            } else copy(d.decl);
            emit("; const " + d.type);
        }
        emit(d.lo + " = (");
        copy(d.lower);
        emit(");");
        if (deduce) emit("using " + d.type + " = std::remove_cv_t<decltype(" + d.lo + ")>;");
        if (c) {
            emit(omp_c_integral(d.lo, true));
            emit("_Static_assert(!__builtin_types_compatible_p(" + d.type + ", _Bool), \"invalid OpenMP loop index\");");
        }
        else emit("static_assert((std::is_integral_v<" + d.type + "> && sizeof(" + d.type
             + ") <= 8 && !std::is_same_v<" + d.type + ",bool>) || std::is_pointer_v<" + d.type
             + "> || std::is_class_v<" + d.type + ">, \"invalid OpenMP loop index\");");
        emit((c ? "__auto_type " : "const auto ") + d.hi + " = (");
        copy(d.upper);
        emit(");");
        if (c) {
            emit(omp_c_integral(d.hi, true));
            emit("_Static_assert(__builtin_classify_type(" + d.lo + ") == __builtin_classify_type(" + d.hi
                 + "), \"inconsistent OpenMP loop bound\");");
        }
        else emit("static_assert(!std::is_integral_v<" + d.type + "> || std::is_integral_v<decltype(" + d.hi
             + ")> || std::is_enum_v<decltype(" + d.hi + ")>, \"expected integral OpenMP loop bound\");");
        if (d.parent) {
            for (const auto& parent : dims) if (parent.var.sym == d.parent) {
                // Pointer differences use the element unit of the parent.
                // Keep the integral width and sign checks distinct from that case.
                if (c) emit("_Static_assert(__builtin_types_compatible_p(" + d.type + "," + parent.type
                    + ") || (__builtin_classify_type(" + parent.lo + ") == 1 && __builtin_classify_type(" + d.lo
                    + ") == 1 && sizeof(" + d.type + ") == sizeof(" + parent.type + ") && ((" + d.type
                    + ")-1 < (" + d.type + ")0) == ((" + parent.type + ")-1 < (" + parent.type
                    + ")0)), \"incompatible OpenMP non-rectangular loop indices\");");
                else emit("static_assert((std::is_pointer_v<" + d.type + "> && std::is_same_v<" + d.type
                     + "," + parent.type + ">) || (std::is_integral_v<" + d.type + "> && std::is_integral_v<"
                     + parent.type + "> && sizeof(" + d.type + ") == sizeof("
                     + parent.type + ") && std::is_signed_v<" + d.type + "> == std::is_signed_v<" + parent.type
                     + ">), \"incompatible OpenMP non-rectangular loop indices\");");
            }
        }
        if (d.empty_only) {
            emit(c ? "_Static_assert(!(" : "static_assert(!(");
            emit("(" + d.type + ")(");
            copy(d.lower);
            emit(d.down ? (d.closed ? ") >= (" : ") > (") : (d.closed ? ") <= (" : ") < ("));
            copy(d.upper);
            emit(")), \"expected a positive OpenMP step in the direction of the condition\");");
        }
        if (!d.stride.empty()) {
            String raw = d.step + "_raw";
            emit((c ? (d.unequal ? "enum { " : "__auto_type ") : (d.unequal ? "constexpr auto " : "const auto ")) + raw + " = (");
            copy(d.stride);
            emit(c && d.unequal ? ") };" : ");");
            if (c) emit(omp_c_integral(raw));
            else emit("static_assert((std::is_integral_v<decltype(" + raw + ")> || std::is_enum_v<decltype(" + raw
                 + ")>) && sizeof(" + raw + ") <= 8, \"expected integral OpenMP step\");");
            if (d.unequal) {
                emit((c ? "_Static_assert(" : "static_assert(") + raw + " == 1 || (" + raw + " < 0 && " + raw
                     + " == -1), \"OpenMP != condition requires a constant unit increment\");");
                emit((c ? "const _Bool " : "const bool ") + d.step + " = " + raw + (d.subtract ? " > 0;" : " < 0;"));
                emit("const __ftl_omp_u64 " + d.count + " = " + d.step + " ? " + distance(d.hi,d.lo)
                     + " : " + distance(d.lo,d.hi) + ";");
                return;
            }
            bool negative = d.down != d.subtract;
            if (!d.empty_only) emit("if (" + raw + (negative ? " >= 0" : " <= 0") + ") __builtin_trap();");
            emit("const __ftl_omp_u64 " + d.step + " = " + (negative ? "0ULL - " : "") + "(__ftl_omp_u64)" + raw + ";");
        }
        String low = d.down ? d.hi : d.lo, high = d.down ? d.lo : d.hi;
        String diff = distance(low,high);
        String valid = low + (d.closed ? " <= " : " < ") + high;
        emit("const __ftl_omp_u64 " + d.count + " = " + valid + " ? ");
        if (d.stride.empty()) emit(diff);
        else {
            emit(diff + " / " + d.step);
            if (!d.closed) emit(" + (" + diff + " % " + d.step + " != 0)");
        }
        if (d.closed) emit(" + 1");
        emit(" : 0;");
        if (d.closed) emit("if (" + valid + " && !" + d.count + ") __builtin_trap();");
    }
    // Each tuple before the last dependent dimension defines a rectangular
    // row. Count the rows once, then intersect each worker's contiguous
    // interval with them. No storage proportional to the trip count is used.
    void rows(bool counting) {
        if (!counting) emit("__ftl_omp_u64 __ftl_offset = 0;");
        for (usize k = 0; k <= prefix; ++k) {
            const auto& d = dims[k];
            if (d.parent) emit_dimension(d);
            if (k == prefix) break;
            String pos = "__ftl_row" + std::to_string(k);
            emit("for (__ftl_omp_u64 " + pos + "=0; " + pos + " < " + d.count
                 + (counting ? "" : " && __ftl_offset < __ftl_e") + "; ++" + pos + ") {");
            emit(d.type);
            out.push_back(d.var);
            emit("=" + value(d, pos) + ";");
        }
        emit("__ftl_omp_u64 __ftl_width = " + dims[prefix].count + ";");
        for (usize k = prefix + 1; k < dims.size(); ++k) {
            const String& count = dims[k].count;
            if (counting) emit("if (" + count + " && __ftl_width > ~0ULL / " + count + ") __builtin_trap();");
            emit("__ftl_width *= " + count + ";");
        }
        if (counting) {
            emit("if (__ftl_n > ~0ULL - __ftl_width) __builtin_trap(); __ftl_n += __ftl_width;");
            for (usize k = 0; k < prefix; ++k) emit("}");
        } else emit(R"(
const __ftl_omp_u64 __ftl_origin = __ftl_offset;
__ftl_offset += __ftl_width;
if (__ftl_offset <= __ftl_b) continue;
for (__ftl_omp_u64 __ftl_i = __ftl_b > __ftl_origin ? __ftl_b : __ftl_origin;
     __ftl_i < __ftl_offset && __ftl_i < __ftl_e; ++__ftl_i) {
__ftl_omp_u64 __ftl_pos = __ftl_i - __ftl_origin;
)");
    }
    void read_dimensions() {
        if (nonmonotonic && ordered)
            fatal(loc, "incompatible nonmonotonic OpenMP schedule");
        usize n = doacross ? doacross : collapsed();
        for (usize k = 0; k < n; ++k) {
            if (k) read_nest();
            if ((!k && transform_only) || transform_at()) n = read_transforms(k,n);
            parse_dimension();
        }
        if (prefix && !transforms.empty()) fatal(loc, "OpenMP loop transformation requires rectangular loops");
        if ((prefix || ordered || !transforms.empty()) && intervening)
            fatal(loc, "unsupported imperfect OpenMP loop nest with ordering, transformation or dependent bounds");
        if (prefix && (scheduled || ordered)) fatal(loc, "OpenMP schedule or ordered on non-rectangular loop");
        if (!permutation.empty()) permute_dimensions();
    }
    void declare() {
        read_dimensions();
        emit_bounds();
    }
    void emit_bounds() {
        for (const auto& d : dims) if (!d.parent) emit_dimension(d);
        transform_bounds();
        if (prefix) {
            emit("__ftl_omp_u64 __ftl_n = 0;");
            rows(true);
        } else if (collapsed() == 1) emit("const __ftl_omp_u64 __ftl_n = " + transform_count(0,0) + ";");
        else {
            emit("__ftl_omp_u64 __ftl_n = 1;");
            for (usize k = 0; k < collapsed(); ++k) {
                String n = transform_count(0,k);
                emit("if (" + n + " && __ftl_n > ~0ULL / " + n + ") __builtin_trap();");
                emit("__ftl_n *= " + n + ";");
            }
        }
        if (!chunk.empty() && !cyclic()) {
            emit(lex_options.cxx ? "const auto __ftl_chunk_raw = (" : "__auto_type __ftl_chunk_raw = (");
            copy(chunk);
            emit(");");
            if (lex_options.cxx) emit("static_assert(std::is_integral_v<decltype(__ftl_chunk_raw)> || std::is_enum_v<decltype(__ftl_chunk_raw)>,"
                 "\"expected integral OpenMP chunk\");");
            else emit(omp_c_integral("__ftl_chunk_raw"));
            emit("if (__ftl_chunk_raw <= 0) __builtin_trap();"
                 "const __ftl_omp_u64 __ftl_chunk = (__ftl_omp_u64)__ftl_chunk_raw > __ftl_n ? "
                 "(__ftl_n ? __ftl_n : 1) : (__ftl_omp_u64)__ftl_chunk_raw;");
        }
    }
    void capture() {
        for (const auto& d : dims) {
            if (d.parent) continue;
            emit(", " + d.lo);
            if (!d.stride.empty()) emit(", " + d.step);
            if (dims.size() > 1 || lastprivate || !transforms.empty()) emit(", " + d.count);
        }
        transform_capture();
        if (!chunk.empty() && !cyclic()) emit(", __ftl_chunk");
        if (distributed) emit(", __ftl_dist, __ftl_total");
        emit(", __ftl_n");
    }
    bool cyclic() const {
        return !serial && !ordered && !distributed && schedule == "static" && chunk.size() == 1
            && chunk[0].kind == Tok::IntLit && chunk[0].ival == 1;
    }
    bool dispatch() const {
        return !serial && !cyclic() && (ordered || !chunk.empty() || (schedule != "static" && schedule != "auto"));
    }
    String routine() const {
        return String("GOMP_loop_ull_") + (ordered ? "ordered_" : "") + (schedule == "auto" ? String("static") : schedule);
    }
    static String value(const Dimension& d, const String& offset) {
        if (d.unequal && !d.stride.empty())
            return "(" + d.type + ")(" + d.step + " ? " + d.lo + " - (" + offset + ") : "
                + d.lo + " + (" + offset + "))";
        return "(" + d.type + ")(" + d.lo + (d.down ? " - " : " + ") + "(" + offset + ")"
            + (d.stride.empty() ? String() : " * " + d.step) + ")";
    }
    String after_index(u32 sym) const {
        for (const auto& d : dims) if (d.var.sym == sym) return value(d, d.count);
        fatal(loc, "unknown OpenMP lastprivate index");
    }
    void open(bool separate_points = false) {
        if (serial) emit("const __ftl_omp_u64 __ftl_b = 0, __ftl_e = __ftl_n;");
        else if (dispatch()) {
            String size = !chunk.empty() ? "__ftl_chunk" : schedule == "static" || schedule == "auto" ? "0" : "1";
            emit("__ftl_omp_u64 __ftl_b, __ftl_e; if (" + routine() + "_start(1,0,__ftl_n,1,"
                 + (schedule == "runtime" ? String() : size + ",") + "&__ftl_b,&__ftl_e)) do {");
        } else {
            emit("const __ftl_omp_u64 __ftl_tid = omp_get_thread_num(), __ftl_nt = omp_get_num_threads();");
            if (cyclic()) emit(R"(
for (__ftl_omp_u64 __ftl_i = __ftl_tid; __ftl_i < __ftl_n;
     __ftl_i = __ftl_n - __ftl_i > __ftl_nt ? __ftl_i + __ftl_nt : __ftl_n) {
)");
            else emit(R"(
const __ftl_omp_u64 __ftl_q = __ftl_n / __ftl_nt, __ftl_r = __ftl_n % __ftl_nt;
const __ftl_omp_u64 __ftl_b = __ftl_tid * __ftl_q + (__ftl_tid < __ftl_r ? __ftl_tid : __ftl_r);
const __ftl_omp_u64 __ftl_e = __ftl_b + __ftl_q + (__ftl_tid < __ftl_r);
)");
        }
        // Dispatch operates on a team's local interval. Translate the
        // endpoints once, retaining the full iteration space for collapse.
        if (distributed)
            emit("const __ftl_omp_u64 __ftl_db = __ftl_b+__ftl_dist, __ftl_de = __ftl_e+__ftl_dist;"
                 "{ const __ftl_omp_u64 __ftl_b = __ftl_db, __ftl_e = __ftl_de;");
        open_range(separate_points);
    }
    // Preserve a unit-stride typed induction for the SIMD vectorizer.
    void open_typed(const Dimension& d, const String& low, const String& high, u8 hint = 0) {
        emit("const " + d.type + " __ftl_stop = " + value(d, high) + ";");
        usize at = out.size();
        emit("for (" + d.type);
        out[at].suffix = hint;
        out.push_back(d.var);
        emit(" = " + value(d, low) + ";");
        out.push_back(d.var);
        emit(d.down ? " > __ftl_stop; --" : " < __ftl_stop; ++");
        out.push_back(d.var);
        emit(") {");
        bind_range(d);
    }
    // taskloop supplies its own half-open range instead of a workshare.
    void open_range(bool separate_points = false) {
        if (!transforms.empty()) return open_transform(separate_points);
        const Dimension& outer = dims.front();
        if (!cyclic() && !lastprivate && dims.size() == 1 && !outer.closed && outer.stride.empty())
            return open_typed(outer, "__ftl_b", "__ftl_e");
        if (prefix) rows(false);
        else {
            if (!cyclic()) emit("for (__ftl_omp_u64 __ftl_i = __ftl_b; __ftl_i < __ftl_e; ++__ftl_i) {");
            if (dims.size() > 1) emit("__ftl_omp_u64 __ftl_pos = __ftl_i;");
        }
        if (braces && !prefix && !ordered && separate_points && (intervening || !checked_nest)) {
            decode_nest();
            if (!separate_points) open_nest();
            return;
        }
        for (usize k = dims.size(); k-- > prefix;) {
            const auto& d = dims[k];
            String offset = dims.size() == 1 ? String("__ftl_i") : k > prefix ? "__ftl_pos % " + d.count : String("__ftl_pos");
            emit(d.type);
            out.push_back(d.var);
            emit(" = " + value(d, offset) + ";");
            if (k > prefix) emit("__ftl_pos /= " + d.count + ";");
        }
        for (const auto& d : dims) bind_range(d);
    }
    void close(const String& leave = {}, bool defer_end = false) {
        close_nest();
        for (usize k = 0; k < braces; ++k) take(Tok::RBrace);
        for (usize k = 0; k < extra_loops; ++k) emit("}");
        emit("}");
        for (usize k = 0; k < prefix; ++k) emit("}");
        if (distributed) emit("}");
        if (dispatch()) emit("} while (" + routine() + "_next(&__ftl_b,&__ftl_e));");
        if (!leave.empty()) emit(leave + ":;");
        if (dispatch() && !defer_end) emit("GOMP_loop_end_nowait();");
        transform_finish();
    }
};
