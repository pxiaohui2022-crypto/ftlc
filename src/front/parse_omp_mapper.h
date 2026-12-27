// MIT License, see LICENSE
// Only semantic capture analysis knows which variables the region actually
// uses. Parse the worker first, then emit its implicit maps before dispatch.
Stmt* Parser::omp_mapper_statement() {
    SrcLoc loc=next().loc();
    expect(Tok::LParen);
    Vec<Expr*> tables;
    for (int j=0;j<3;++j) {
        tables.push_back(assignment());
        expect(Tok::Comma);
    }
    Expr* root=assignment();
    expect(Tok::Comma);
    i64 capacity=const_int(assignment());
    expect(Tok::RParen);
    Stmt* result=mk_stmt(StmtKind::Block,loc);
    auto& rows=result->list();
    while (!is(Tok::Ident) || interner().name(peek().sym)!="__ftl.omp.mappings") {
        if (is(Tok::Eof) || is(Tok::RBrace)) fatal(loc,"incomplete OpenMP mapping");
        rows.push_back(statement());
    }
    next();
    struct Spec { Type* type; i64 capacity; usize body; };
    Vec<Spec> specs;
    while (accept(Tok::LParen)) {
        Type* type=type_name();
        expect(Tok::Comma);
        i64 n=const_int(assignment());
        expect(Tok::RParen);
        if (!is(Tok::LBrace)) fatal(loc,"missing OpenMP mapper body");
        specs.push_back({type,n,pos_});
        pos_=closer(pos_)+1;
    }
    Override context(omp_mapper_target_,nullptr);
    Stmt* launch=statement();
    auto* target=omp_mapper_target_;
    if (!target) fatal(loc,"missing OpenMP mapper worker");
    for (auto& cap:target->caps) {
        if (!cap.by_ref || !cap.var || !unref(cap.var->ty)->is_struct()) continue;
        if (any_of(target->explicit_caps,[&](const auto& c) { return c.first==cap.var; })) continue;
        for (auto& spec:specs) if (unref(cap.var->ty)->sd==spec.type->sd) {
            capacity+=spec.capacity;
            rows.push_back(expr_stmt(assign(root,cast(addr_of(cap.init),root->ty)),loc));
            Override replay(pos_,spec.body);
            rows.push_back(statement());
            break;
        }
    }
    // Allocate a fixed-size table in the current stack frame. No runtime
    // allocation or per-iteration stack growth is needed for implicit maps.
    for (Expr* table:tables) {
        Var* storage=new_temp(Types::array(table->ty->base,capacity),loc);
        rows.insert(rows.begin(),expr_stmt(assign(table,decay(var_ref(storage,loc))),loc));
    }
    rows.push_back(launch);
    return result;
}
