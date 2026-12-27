// MIT License, see LICENSE
// The native x86 implementation runs target regions on the initial device.
// Ordinary file-scope scalars are firstprivate in a target region, but a
// declared target variable refers to shared storage on the initial device.
void Parser::omp_target_variable(Var* v, bool link, SrcLoc loc) {
    if (omp_groupprivate_vars_.contains(v)) fatal(loc,"conflicting OpenMP groupprivate and declare target");
    if (!v->global || v->tls || omp_threadprivate_vars_.contains(v))
        fatal(loc, "OpenMP declare target requires a variable with static storage duration");
    if (omp_declare_target_.contains(v) && omp_target_link_.contains(v) != link)
        fatal(loc, "conflicting OpenMP declare target enter and link clauses for '{}'", interner().name(v->name));
    omp_declare_target_.insert(v);
    if (link) omp_target_link_.insert(v);
}

bool Parser::omp_target_declaration(StructDef* owner) {
    if (!is(Tok::Ident)) return false;
    auto named = [&](const char* name) { return tok_named(pos_, name); };
    SrcLoc loc = peek().loc();
    if (named("__ftl.omp.requires")) {
        if (depth() || class_body_depth_) fatal(loc, "OpenMP requires must appear at file or namespace scope");
        next();
        return true;
    }
    if (named("__ftl.omp.target.end")) {
        if (omp_target_regions_.empty() || omp_target_regions_.back().first != cur_ns_
            || omp_target_regions_.back().second != owner || (depth() && !owner))
            fatal(loc, "OpenMP end declare target in a different scope");
        next();
        omp_target_regions_.pop_back();
        return true;
    }
    bool region = named("__ftl.omp.target.begin");
    if (!region && !named("__ftl.omp.target.list")) return false;
    if (region && depth() && !owner) fatal(loc, "OpenMP begin declare target in a block scope");
    next();
    auto done = [&]() { return named("__ftl.omp.target.done"); };
    UnorderedSet<void*> seen;
    bool indirect = false, device = false, any = true, nohost = false, linked = false;
    auto list = [&](bool link) {
        linked |= link;
        expect(Tok::LParen);
        do {
            int q = cxx() ? skip_qualifiers() : qual_none;
            const Token& id = expect(Tok::Ident);
            const Entry* e = lookup_q(q, id.sym);
            if (!e || (e->kind != EntryKind::Var && e->kind != EntryKind::Func))
                fatal(id.loc(), "expected a variable or function in OpenMP declare target");
            if (!seen.insert(e->p).second)
                fatal(id.loc(), "duplicate OpenMP declare target item '{}'", interner().name(id.sym));
            if (e->kind == EntryKind::Var) {
                omp_target_variable(static_cast<Var*>(e->p), link, id.loc());
            } else {
                if (link) fatal(id.loc(), "OpenMP link clause requires variables");
                auto* f = static_cast<Func*>(e->p);
                if (f->next_overload)
                    fatal(id.loc(), "overloaded function in explicit OpenMP declare target list");
            }
        } while (accept(Tok::Comma));
        expect(Tok::RParen);
    };
    if (!region && is(Tok::LParen)) {
        list(false);
        if (!done()) fatal(loc, "unexpected clause after OpenMP declare target list");
    }
    while (!done()) {
        if (!region && (named("enter") || named("to") || named("link"))) {
            bool link = named("link");
            next();
            list(link);
        } else if (!device && named("device_type")) {
            device = true;
            next();
            expect(Tok::LParen);
            any = named("any");
            nohost = named("nohost");
            if (!any && !nohost && !named("host")) fatal(loc, "invalid OpenMP device_type");
            next();
            expect(Tok::RParen);
        } else if (!indirect && named("indirect")) {
            indirect = true;
            next();
            if (accept(Tok::LParen)) {
                Expr* test = rvalue(assignment());
                i64 value;
                if (!test->ty->is_integer() || !constant_int(test, &value))
                    fatal(loc, "expected constant expression in OpenMP indirect clause");
                expect(Tok::RParen);
            }
        } else fatal(loc, "invalid OpenMP declare target clause");
        if (accept(Tok::Comma) && done()) fatal(loc, "missing OpenMP declare target clause");
    }
    if (indirect && !any) fatal(loc, "OpenMP indirect requires device_type(any)");
    if (linked && nohost) fatal(loc, "OpenMP link conflicts with device_type(nohost)");
    if (!region && seen.empty()) fatal(loc, "OpenMP declare target requires an enter or link list");
    if (region) omp_target_regions_.push_back({cur_ns_,owner});
    next();
    return true;
}
