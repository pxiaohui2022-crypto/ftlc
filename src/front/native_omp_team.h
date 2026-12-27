// MIT License, see LICENSE
// The host runtime accepts one requested width. Evaluate an explicit list
// at encounter time, then install its tail in each generated implicit task.
// A nested construct can override this list without changing its parent.
template<class Emit> struct OmpTeamSize {
    const Vec<Token>& in;
    Vec<Token>& out;
    usize& i;
    SrcLoc loc;
    Emit& emit;
    Vec<Vec<Token>> counts;
    Vec<Token> message, progress;
    bool strict = false, severity = false, warning = false, safe = false;
    String first;
    bool c = !lex_options.cxx;
    void copy(const Vec<Token>& ts) { out.insert(out.end(),ts.begin(),ts.end()); }
    template<class Word,class Accept,class Expression>
    bool clause(Word& word, Accept& accept, Expression& expression) {
        auto modifier = [&](bool allow_strict) {
            if (in[i].kind != Tok::LParen) fatal(loc,"expected an OpenMP argument");
            usize start = i++;
            bool named = false, exact = false;
            while (i+1 < in.size() && (in[i+1].kind == Tok::Comma || in[i+1].kind == Tok::Colon)) {
                if (allow_strict && !exact && accept("strict")) exact = true;
                else if (!named && accept("parallel")) named = true;
                else break;
                if (in[i++].kind == Tok::Colon) {
                    if (exact) strict = true;
                    return;
                }
            }
            i = start+1;
        };
        if (counts.empty() && accept("num_threads")) {
            modifier(true);
            for (;;) {
                usize a = i;
                int depth = 0;
                while (i < in.size()) {
                    Tok k = in[i].kind;
                    if (k == Tok::Eof || word("__ftl.omp.end")) fatal(loc,"incomplete OpenMP num_threads list");
                    if (!depth && (k == Tok::Comma || k == Tok::RParen)) break;
                    if (k==Tok::LParen || k==Tok::LBrack || k==Tok::LBrace) ++depth;
                    if (k==Tok::RParen || k==Tok::RBrack || k==Tok::RBrace) --depth;
                    ++i;
                }
                if (i==a || i>=in.size()) fatal(loc,"empty OpenMP thread count");
                counts.emplace_back(in.begin()+a,in.begin()+i);
                const auto& v=counts.back();
                if ((v.size()==1 && v[0].kind==Tok::IntLit && v[0].ival<=0)
                    || (v.size()==2 && v[0].kind==Tok::Minus && v[1].kind==Tok::IntLit))
                    fatal(loc,"expected positive OpenMP thread count");
                if (in[i++].kind==Tok::RParen) break;
            }
        } else if (!safe && accept("safesync")) {
            safe=true;
            if (in[i].kind==Tok::LParen) {
                usize start=i;
                modifier(false);
                usize arg=i;
                i=start;
                progress=expression();
                progress.erase(progress.begin(),progress.begin()+(arg-start-1));
                if (progress.empty()) fatal(loc,"empty OpenMP safesync width");
            }
        } else if (!severity && accept("severity")) {
            severity=true;
            modifier(false);
            warning=accept("warning");
            if ((!warning && !accept("fatal")) || in[i++].kind!=Tok::RParen)
                fatal(loc,"invalid OpenMP parallel severity");
        } else if (message.empty() && accept("message")) {
            usize start=i;
            modifier(false);
            usize arg=i;
            i=start;
            message=expression();
            message.erase(message.begin(),message.begin()+(arg-start-1));
            if (message.empty()) fatal(loc,"empty OpenMP parallel message");
        } else return false;
        return true;
    }
    void prepare(Vec<String>& tail, usize& serial) {
        // A libgomp host thread is an independent progress unit. Any
        // positive compatible width therefore satisfies the constraint.
        if (!progress.empty()) {
            emit(c ? "_Static_assert((((" : "static_assert((((");
            copy(progress);
            emit(") | 0) > 0), \"expected positive constant OpenMP safesync width\");");
        }
        if (!message.empty()) {
            if (strict) emit("const char* __ftl_team_message=(");
            else emit("if (0) GOMP_warning((");
            copy(message);
            emit(strict ? ");" : "),~0UL);");
        }
        if (counts.size() > 1) tail.clear();
        else if (!tail.empty()) tail.erase(tail.begin());
        if (!strict && counts.size()<=1) return;
        for (usize j=0; j<counts.size(); ++j) {
            String id="__ftl_team_count"+std::to_string(serial++);
            emit((c ? "__auto_type " : "const auto ")+id+"=(");
            copy(counts[j]);
            emit(");");
            if (c) emit(omp_c_integral(id));
            else emit("static_assert(std::is_integral_v<decltype("+id+")> || std::is_enum_v<decltype("+id+")>,"
                      "\"expected integral OpenMP thread count\");");
            emit("if ("+id+"<=0 || (unsigned long long)"+id+">2147483647ULL) "
                 "GOMP_error(\"invalid OpenMP thread count\",~0UL);");
            if (!j) first=id;
            else tail.push_back(id);
        }
    }
    void requested() {
        if (!first.empty()) emit(first);
        else if (counts.empty()) emit("0");
        else { emit("("); copy(counts.front()); emit(")"); }
    }
    void capture(const Vec<String>& tail) {
        if (strict) {
            emit(", "+first);
            if (!message.empty()) emit(", __ftl_team_message");
        }
        for (const auto& name:tail) emit(", "+name);
    }
    void enter(const Vec<String>& tail) {
        if (strict) {
            emit("if (omp_get_num_threads()!=(int)"+first+") { if (!omp_get_thread_num()) ");
            emit(warning ? "GOMP_warning(" : "GOMP_error(");
            emit(message.empty() ? "\"OpenMP strict num_threads request not satisfied\"" : "__ftl_team_message");
            emit(",~0UL); GOMP_barrier(); }");
        }
        if (!tail.empty()) emit("omp_set_num_threads((int)"+tail.front()+");");
    }
};
