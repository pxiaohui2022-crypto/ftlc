// MIT License, see LICENSE
// Informational directives describe guarantees supplied by the programmer.
// In particular, a holds expression is checked in its original scope but
// must never generate a load, call, temporary destruction or other effect.
void Parser::omp_assumptions(bool block) {
    Token marker = next();
    SrcLoc loc = marker.loc();
    StringView op = interner().name(marker.sym);
    if (block != (op == "__ftl.omp.assume") || (!block && (depth() || class_body_depth_)))
        fatal(loc, "invalid scope for OpenMP assumption directive");
    if (op == "__ftl.omp.assumes.begin") omp_assumption_ns_.push_back(cur_ns_);
    if (op == "__ftl.omp.assumes.end") {
        if (omp_assumption_ns_.empty() || omp_assumption_ns_.back()!=cur_ns_)
            fatal(loc,"OpenMP end assumes in a different scope");
        omp_assumption_ns_.pop_back();
        return;
    }
    auto done = [&] { return tok_named(pos_,"__ftl.omp.assumes.done"); };
    auto directive = [&] {
        String name;
        while (!is(Tok::RParen) && !is(Tok::Comma)) {
            Token t = next();
            if (!name.empty()) name += '_';
            if (t.kind == Tok::Ident) name += interner().name(t.sym);
            else if (t.kind >= Tok::KwInt && t.kind <= Tok::KwNoexcept) name += keyword_text(t.kind);
            else fatal(loc,"expected a directive name in OpenMP assumption");
        }
        for (StringView d : {"allocators","atomic","barrier","cancel","cancellation_point","critical",
                "depobj","dispatch","distribute","error","flush","for","fuse","interchange","interop",
                "loop","masked","master","ordered","parallel","reverse","scan","scope","section",
                "sections","simd","single","target","target_data","target_enter_data","target_exit_data",
                "target_update","task","taskgraph","taskgroup","taskloop","taskwait","taskyield",
                "teams","tile","unroll","workdistribute"})
            if (d == name) return interner().intern(name);
        fatal(loc,"invalid directive '{}' in OpenMP assumption",name);
    };
    UnorderedSet<u32> flags;
    do {
        if (done()) fatal(loc,"missing OpenMP assumption clause");
        Token id = expect(Tok::Ident);
        StringView key = interner().name(id.sym);
        if (key == "contains" || key == "absent") {
            expect(Tok::LParen);
            UnorderedSet<u32> names;
            do {
                if (!names.insert(directive()).second) fatal(loc,"duplicate OpenMP directive name");
            } while (accept(Tok::Comma));
            expect(Tok::RParen);
        } else if (key == "holds") {
            expect(Tok::LParen);
            Override uneval(decltype_depth_,decltype_depth_+1);
            condition(assignment());
            expect(Tok::RParen);
        } else if (key == "no_openmp" || key == "no_openmp_routines" ||
                   key == "no_openmp_constructs" || key == "no_parallelism") {
            if (!flags.insert(id.sym).second) fatal(loc, "repeated OpenMP assumption '{}'",key);
            if (accept(Tok::LParen)) {
                Expr* e = rvalue(assignment());
                i64 n;
                if (!e->ty->is_integer() || !constant_int(e,&n))
                    fatal(id.loc(), "expected constant OpenMP assumption argument");
                expect(Tok::RParen);
            }
        } else fatal(id.loc(),"unknown OpenMP assumption '{}'",key);
        if (accept(Tok::Comma) && done()) fatal(loc,"missing OpenMP assumption clause");
    } while (!done());
    next();
}
