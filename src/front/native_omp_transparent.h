// MIT License, see LICENSE
// libgomp compares dependences between siblings. For a transparent
// parent consisting of one child submission, proxy the child's stable
// shared locators at the parent level. The child remains a real task.
// Never move an index expression or a private address out of its scope.
template<class Emit, class Items, class Skip>
static bool omp_transparent_edges(OmpDependPlan<Emit>& deps, const Items& items, u32 begin,
                                  const Skip& skip, bool loop, bool own_dep) {
    const auto& in=deps.in;
    const usize first=deps.i, stop=skip(skip,first,0);
    auto word=[&](usize p,StringView s) {
        return p<stop && in[p].kind==Tok::Ident && interner().name(in[p].sym)==s;
    };
    auto marker=[&](usize p,u32 sym) {
        return p<stop && in[p].kind==Tok::Ident && in[p].sym==sym;
    };
    bool compound=deps.at(first)==Tok::LBrace;
    usize child=first+compound;
    bool forwarded=false;
    for (usize p=first;p<stop;++p) {
        if (!marker(p,begin)) continue;
        usize head=p;
        bool generating=word(p+1,"task") || word(p+1,"taskwait") || word(p+1,"target");
        p+=2;
        while (p<stop && !marker(p,deps.end)) {
            if (word(p,"transparent")) fatal(in[p].loc(),"nested OpenMP transparent tasks are unsupported");
            if (!generating || !word(p,"depend") || deps.at(p+1)!=Tok::LParen) {
                if (deps.at(p)!=Tok::LParen) { ++p; continue; }
                int n=1;
                while (n && ++p<stop) n+=(deps.at(p)==Tok::LParen)-(deps.at(p)==Tok::RParen);
                if (p==stop) fatal(deps.loc,"unterminated OpenMP transparent child clause");
                ++p;
                continue;
            }
            if (loop || own_dep || head!=child || !word(head+1,"task") || skip(skip,head,0)!=stop-compound)
                fatal(deps.loc,"unsupported OpenMP transparent dependence graph");
            ++p;
            OmpDependPlan<Emit> nested{in,deps.out,p,deps.loc,deps.end,deps.emit};
            nested.parse();
            auto& c=nested.clauses.front();
            if (!c.iters.empty() || c.kind==OmpDependPlan<Emit>::Object)
                fatal(deps.loc,"unsupported dynamic OpenMP transparent dependence");
            for (const auto& l:c.list) {
                if (l.item.size()!=1 || l.item[0].kind!=Tok::Ident || !l.lengths.empty() ||
                    none_of(items,[&](const auto& v) {
                        return v.var.sym==l.item[0].sym && v.clause=="shared";
                    }))
                    fatal(deps.loc,"OpenMP transparent proxy requires an explicitly shared locator");
            }
            deps.clauses.push_back(std::move(c));
            forwarded=true;
        }
    }
    return forwarded;
}
