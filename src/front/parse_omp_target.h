// MIT License, see LICENSE
// The native x86 implementation runs target regions on the initial device.
// Ordinary file-scope scalars are firstprivate in a target region, but a
// declared target variable refers to shared storage on the initial device.
void Parser::omp_target_variable(Var* v, TargetStorage storage, SrcLoc loc) {
    if (omp_groupprivate_vars_.contains(v) && storage != TargetStorage::Local && storage != TargetStorage::Implicit)
        fatal(loc,"conflicting OpenMP groupprivate and declare target");
    if (!v->global || v->tls || omp_threadprivate_vars_.contains(v))
        fatal(loc, "OpenMP declare target requires a variable with static storage duration");
    // Explicit clauses override an implicit mapping from the surrounding
    // region. On the initial device a device-local variable is the original.
    if (storage != TargetStorage::Implicit) {
        auto [it, fresh] = omp_target_storage_.try_emplace(v,storage);
        if (!fresh && it->second != storage)
            fatal(loc, "conflicting OpenMP declare target storage for '{}'", interner().name(v->name));
    }
    omp_declare_target_.insert(v);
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
    bool associated = named("__ftl.omp.target.associated");
    TargetDecl decl;
    decl.procedure = named("__ftl.omp.target.function");
    if (!region && !associated && !decl.procedure && !named("__ftl.omp.target.list")) return false;
    if (region && depth() && !owner) fatal(loc, "OpenMP begin declare target in a block scope");
    next();
    auto done = [&]() { return named("__ftl.omp.target.done"); };
    UnorderedSet<void*> seen;
    bool indirect = false, device = false, any = true, nohost = false, linked = false;
    auto list = [&](TargetStorage storage) {
        linked |= storage==TargetStorage::Link;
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
                Var* var = static_cast<Var*>(e->p);
                if (storage == TargetStorage::Implicit)
                    omp_target_variable(var, omp_groupprivate_vars_.contains(var) ? TargetStorage::Local : TargetStorage::Enter, id.loc());
                else omp_target_variable(var,storage,id.loc());
            } else {
                if (storage==TargetStorage::Link || storage==TargetStorage::Local)
                    fatal(id.loc(), "OpenMP link and local clauses require variables");
                auto* f = static_cast<Func*>(e->p);
                if (f->next_overload)
                    fatal(id.loc(), "overloaded function in explicit OpenMP declare target list");
            }
        } while (accept(Tok::Comma));
        expect(Tok::RParen);
    };
    if (!region && !associated && is(Tok::LParen)) {
        list(TargetStorage::Implicit);
        if (!done()) fatal(loc, "unexpected clause after OpenMP declare target list");
    }
    while (!done()) {
        if (!region && (named("enter") || named("to") || named("link") || named("local"))) {
            TargetStorage storage = named("local") ? TargetStorage::Local
                : named("link") ? TargetStorage::Link : TargetStorage::Enter;
            next();
            if (associated) {
                if (is(Tok::LParen) || decl.storage != TargetStorage::Implicit)
                    fatal(loc,"OpenMP decl attribute requires one storage clause without a list");
                decl.storage = storage;
                linked |= storage==TargetStorage::Link;
            } else list(storage);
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
    if (region) omp_target_regions_.push_back({cur_ns_,owner});
    next();
    if (!region && seen.empty()) {
        if (owner || depth() || is(Tok::Eof) || is(Tok::KwNamespace))
            fatal(loc,"expected an OpenMP declare target declaration at file or namespace scope");
        decl.procedure = !associated;
        if (decl.storage==TargetStorage::Implicit) decl.storage = TargetStorage::Enter;
        Override attaching(omp_attached_target_,&decl);
        top_level();
        if (!decl.bound) fatal(loc,"expected a variable or function in OpenMP declare target");
    }
    return true;
}
