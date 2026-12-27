// MIT License, see LICENSE
// Resolve static alternatives once, and lower the surviving dynamic prefix
// to a single if/else chain. The original loop/body belongs to each arm,
// so normal OpenMP lowering can process combined and nested constructs.
template<class Group, class Statement>
static void omp_select_directives(LexResult& lx, usize first, u32 begin, u32 end, Group& group, Statement& statement) {
    const auto& ts = lx.tokens;
    auto mark = [&](usize p, u32 id) { return p < ts.size() && ts[p].kind == Tok::Ident && ts[p].sym == id; };
    auto word = [&](usize p) { return p < ts.size() ? omp_word(ts[p]) : StringView{}; };
    bool found = false;
    for (usize k = first; k < ts.size(); ++k) if (mark(k,begin) && word(k+1) == "metadirective") {
        found = true;
        break;
    }
    if (!found) return;
    OmpRequirements req;
    Vec<Token> out(ts.begin(),ts.begin()+first);
    auto copy = [&](usize a, usize b) {
        if (b > ts.size() || a > b) fatal("invalid OpenMP directive extent");
        out.insert(out.end(), ts.begin()+a, ts.begin()+b);
    };
    auto construct = [&](usize p, usize stop) {
        String traits;
        if (word(p) == "target" && (word(p+1) == "data" || word(p+1) == "enter" ||
            word(p+1) == "exit" || word(p+1) == "update")) return traits;
        while (p < stop) {
            StringView w = word(p++);
            if (char t = omp_trait(w)) traits += t;
            else if (w != "distribute" && w != "loop" && w != "taskloop" && w != "master" && w != "masked") break;
        }
        return traits;
    };
    struct Candidate { OmpMatch match; usize start, stop; u64 rank; };
    auto expand = [&](auto&& self, usize i, usize last, String active, usize depth) -> void {
        if (depth > 128) fatal("excessive OpenMP metadirective nesting");
        while (i < last) {
            usize start = i;
            while (i < last && !mark(i,begin)) ++i;
            copy(start,i);
            if (i == last) break;
            usize p = i+1, stop = p;
            SrcLoc loc = ts[i].loc();
            while (stop < last && !mark(stop,end)) ++stop;
            if (stop == last) fatal(loc,"unterminated OpenMP directive");
            if (word(p) != "metadirective") {
                if (word(p) == "requires") {
                    usize q = p+1;
                    req.parse(ts,q,end,loc);
                }
                String traits = construct(p,stop);
                copy(i,stop+1);
                i = stop+1;
                if (!traits.empty()) {
                    usize after = statement(statement,i,0);
                    self(self,i,after,traits.starts_with("t") ? traits : active + traits,depth+1);
                    i = after;
                }
                continue;
            }
            Vec<Candidate> candidates;
            bool otherwise = false, structured = false, standalone = false;
            for (++p; p < stop;) {
                if (otherwise) fatal(loc,"OpenMP otherwise must be last");
                if (word(p) == "otherwise" || word(p) == "default") otherwise = true;
                else if (word(p) != "when") fatal(loc,"expected OpenMP when or otherwise");
                if (++p >= stop || ts[p].kind != Tok::LParen) fatal(loc,"expected '(' after OpenMP clause");
                usize then = group(p)-1;
                if (then >= stop) fatal(loc,"unterminated OpenMP metadirective clause");
                ++p;
                OmpMatch sel;
                if (!otherwise) {
                    OmpSelector parser{lx,ts,p,then,req,loc};
                    sel = parser.parse();
                    parser.need(Tok::Colon);
                }
                u64 rank = sel.rank(active);
                if (p < then && word(p) == "nothing") {
                    if (++p != then) fatal(loc,"unexpected OpenMP nothing clause");
                }
                if (rank) {
                    if (p != then) {
                        StringView tag = word(p);
                        if (tag == "barrier" || tag == "flush" || tag == "taskwait" || tag == "taskyield"
                            || tag == "error" || tag == "cancel" || tag == "cancellation") standalone = true;
                        else structured = true;
                    }
                    candidates.push_back({std::move(sel),p,then,otherwise ? 0 : rank});
                }
                p = then+1;
                if (p < stop && ts[p].kind == Tok::Comma && ++p == stop) fatal(loc,"missing OpenMP metadirective clause");
            }
            if (!otherwise) candidates.push_back({{},stop,stop,0});
            for (auto& a : candidates)
                for (const auto& b : candidates)
                    if (b.rank && a.match.less_specific(b.match)) a.rank = 0;
            stable_sort(candidates, [](const Candidate& a, const Candidate& b){return a.rank > b.rank;});
            usize after = stop+1;
            if (structured && !standalone) after = statement(statement,after,0);
            else if (structured && candidates.front().match.dynamic())
                fatal(loc,"incompatible dynamic OpenMP metadirective variants");
            auto add = [&](Tok kind) {
                Token t = ts[i];
                t.kind = kind;
                t.spelling = 0;
                out.push_back(t);
            };
            bool dynamic = candidates.front().match.dynamic();
            if (dynamic) add(Tok::LBrace);
            for (const Candidate& c : candidates) {
                if (c.match.dynamic()) {
                    add(Tok::KwIf);
                    add(Tok::LParen);
                    if (c.match.device_end) {
                        Token t = ts[i];
                        t.sym = interner().intern("__ftl_omp_initial_device");
                        t.spelling = 0;
                        out.push_back(t);
                        add(Tok::LParen);
                        copy(c.match.device_arg,c.match.device_end);
                        add(Tok::RParen);
                        if (c.match.condition_end) add(Tok::AmpAmp);
                    }
                    if (c.match.condition_end) {
                        add(Tok::LParen);
                        copy(c.match.condition,c.match.condition_end);
                        add(Tok::RParen);
                    }
                    add(Tok::RParen);
                }
                if (dynamic) add(Tok::LBrace);
                if (c.start != c.stop) {
                    out.push_back(ts[i]);
                    copy(c.start,c.stop);
                    out.push_back(ts[stop]);
                }
                if (after != stop+1) {
                    String traits = construct(c.start,c.stop);
                    self(self,stop+1,after,traits.starts_with("t") ? traits : active + traits,depth+1);
                }
                if (dynamic) add(Tok::RBrace);
                if (!c.match.dynamic()) break;
                add(Tok::KwElse);
            }
            if (dynamic) add(Tok::RBrace);
            i = after;
        }
    };
    expand(expand,first,ts.size(),{},0);
    lx.tokens.swap(out);
}
