// MIT License, see LICENSE
// Included in OmpLoopPlan. For a rectangular collapsed loop execute
// intervening code once per logical iteration. Restore the original
// lexical scopes in outer-to-inner order, including any local objects.
struct Nest {
    Vec<Token> before;
    usize depth = 0;
};
Vec<Nest> nest;
bool intervening = false, checked_nest = false, nest_pending = false, nest_open = false;

// The rank is needed before semantic analysis. Accept unambiguous
// literal arithmetic here and diagnose malformed or overflowing counts.
usize literal_count(const Vec<Token>& expr) const {
    usize p = 0;
    auto next = [&] { return p < expr.size() ? expr[p].kind : Tok::Eof; };
    auto bad = [&] { fatal(loc, "expected a positive OpenMP loop count"); };
    auto read_expr = [&](auto&& self, int min_priority, unsigned depth) -> i64 {
        if (depth > 128) bad();
        i64 value = 0;
        if (next() == Tok::LParen) {
            ++p;
            value = self(self,0,depth+1);
            if (next() != Tok::RParen) bad();
            ++p;
        } else if (next() == Tok::Plus || next() == Tok::Minus) {
            Tok sign = expr[p++].kind;
            value = self(self,3,depth+1);
            if (sign == Tok::Minus && __builtin_sub_overflow(i64(0),value,&value)) bad();
        } else if (next() == Tok::IntLit && expr[p].ival >= 0) value = expr[p++].ival;
        else bad();
        for (;;) {
            Tok op = next();
            int priority = op == Tok::Plus || op == Tok::Minus ? 1
                : op == Tok::Star || op == Tok::Slash || op == Tok::Percent ? 2 : -1;
            if (priority < min_priority) return value;
            ++p;
            i64 rhs = self(self,priority+1,depth+1);
            if (op == Tok::Plus) {
                if (__builtin_add_overflow(value,rhs,&value)) bad();
            } else if (op == Tok::Minus) {
                if (__builtin_sub_overflow(value,rhs,&value)) bad();
            } else if (op == Tok::Star) {
                if (__builtin_mul_overflow(value,rhs,&value)) bad();
            } else {
                if (!rhs || (value == INT64_MIN && rhs == -1)) bad();
                value = op == Tok::Slash ? value/rhs : value%rhs;
            }
        }
    };
    i64 n = read_expr(read_expr,0,0);
    if (p != expr.size() || n <= 0) bad();
    return usize(n);
}

void intervening_token(usize& depth) {
    Tok t = kind();
    if (t == Tok::Eof || t == Tok::KwFor || t == Tok::KwDo || t == Tok::KwWhile
        || t == Tok::KwBreak || t == Tok::KwContinue || t == Tok::KwReturn || t == Tok::KwGoto
        || (t == Tok::Ident && (in[i].sym == begin || in[i].sym == end)))
        fatal(loc, "invalid intervening code in collapsed OpenMP loop");
    if (t == Tok::LBrace) ++depth;
    if (t == Tok::RBrace) --depth;
    ++i;
}

void read_nest() {
    nest.emplace_back();
    if (kind() != Tok::LBrace) return;
    Nest& level = nest.back();
    usize start = i;
    Vec<bool> blocked;
    do {
        if (kind() == Tok::LBrace) {
            Tok prev = i == start ? Tok::Semi : in[i-1].kind;
            blocked.push_back(prev != Tok::LBrace && prev != Tok::Semi && prev != Tok::RBrace);
        } else if (kind() == Tok::RBrace) blocked.pop_back();
        intervening_token(level.depth);
        if (!level.depth) fatal(loc, "too few loops for OpenMP collapse");
    } while (kind() != Tok::KwFor && !transform_at());
    Tok prev = in[i-1].kind;
    if (contains(blocked, true) || (prev != Tok::LBrace && prev != Tok::RBrace && prev != Tok::Semi))
        fatal(loc, "expected canonical OpenMP loop after intervening statement");
    braces += level.depth;
    intervening |= i-start != level.depth;
    level.before.assign(in.begin()+start, in.begin()+i);
}

template<class StatementEnd>
void check_nest(const StatementEnd& statement_end, bool scan) {
    checked_nest = true;
    usize p = statement_end(statement_end,i,0);
    for (usize k = 0; k < braces; ++k, ++p)
        if (p >= in.size() || in[p].kind != Tok::RBrace) { intervening = true; break; }
    if (intervening && (scan || prefix || ordered || !transforms.empty()))
        fatal(loc, "unsupported intervening code in OpenMP ordered, scan, transformed or dependent loop");
}

static String ordinal(usize k) { return "__ftl_axis" + std::to_string(k); }

void decode_nest() {
    for (usize k = dims.size(); k-- > 0;) {
        String n = dims[k].count;
        emit("const __ftl_omp_u64 " + ordinal(k) + " = __ftl_pos" + (k ? " % " + n : String()) + ";");
        if (k) emit("__ftl_pos /= " + n + ";");
    }
    nest_pending = true;
}

void open_nest() {
    nest_pending = false;
    nest_open = true;
    // A continue skips the remainder of this logical iteration, including
    // its trailing code. The lastprivate writeback is outside the guard.
    if (lastprivate) emit("do {");
    for (usize k = 0; k < dims.size(); ++k) {
        if (k) copy(nest[k-1].before);
        emit("{ " + dims[k].type);
        out.push_back(dims[k].var);
        emit(" = " + value(dims[k], ordinal(k)) + ";");
        bind_range(dims[k]);
    }
}

void close_nest() {
    if (!nest_open) return;
    nest_open = false;
    for (usize k = dims.size(); k-- > 0;) {
        emit("}");
        if (!k) break;
        usize start = i, depth = nest[k-1].depth;
        while (depth) intervening_token(depth);
        out.insert(out.end(), in.begin()+start, in.begin()+i);
    }
    if (lastprivate) emit("} while (0);");
    braces = 0;
}
