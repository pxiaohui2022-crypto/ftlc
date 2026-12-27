// MIT License, see LICENSE
// Both allocate forms name a declaration in the current block. Bind its
// storage before initialization so constructors and references see the
// allocated object from the beginning. The existing Var::at_ptr path
// suppresses the original stack slot and applies to ordinary uses too.
void Parser::omp_allocate(Stmt* block, bool directive) {
    Token marker=next();
    SrcLoc loc=marker.loc();
    expect(Tok::LParen);
    Token name=expect(Tok::Ident);
    const Entry* entry=lookup(name.sym);
    if (!entry || entry->kind!=EntryKind::Var || entry->depth!=depth())
        fatal(loc,"OpenMP allocate requires a variable declared in this scope");
    Var* v=static_cast<Var*>(entry->p);
    if (v->global || v->tls || v->alias || v->ty->kind==TypeKind::Ref || v->in_return_slot
        || v->at_ptr || (omp_storage_.contains(v) && omp_storage_[v].handle))
        fatal(loc,"OpenMP allocate requires an unallocated automatic object");
    expect(Tok::Comma);
    usize locals_before=fn_->locals.size();
    Expr* allocator=assignment();
    if (!allocator->ty->is_integer() && !allocator->ty->is_enum)
        fatal(loc,"expected an OpenMP allocator handle");
    if (directive && marker.suffix) {
        const Entry* type=lookup(interner().intern("omp_allocator_handle_t"));
        if (!type || type->kind!=EntryKind::Type ||
            !same_type(Types::unqual(allocator->ty),Types::unqual(static_cast<Type*>(type->p))))
            fatal(loc,"expected an OpenMP allocator handle");
        // The allocator expression moves to immediately before v's
        // initializer. A later declaration would read uninitialized storage.
        auto end=fn_->locals.begin()+locals_before;
        auto first=std::find(fn_->locals.begin(),end,v);
        auto check=[&](auto&& self, const Expr* e) -> void {
            if (!e) return;
            if (e->kind==ExprKind::StmtExpr)
                fatal(loc,"statement expressions in an OpenMP allocator are unsupported");
            if (e->kind==ExprKind::Var && std::find(first,end,e->var)!=end)
                fatal(loc,"OpenMP allocator variable '{}' must be declared before '{}'",
                    interner().name(e->var->name),interner().name(v->name));
            self(self,e->a);
            self(self,e->b);
            self(self,e->third());
            for (auto* arg:e->cargs()) self(self,arg);
        };
        check(check,allocator);
    }
    expect(Tok::Comma);
    Expr* alignment=assignment();
    i64 requested=0;
    if (!alignment->ty->is_integer() || !constant_int(alignment,&requested) || requested<=0
        || (requested & (requested-1)))
        fatal(loc,"OpenMP allocation alignment must be a positive constant power of two");
    expect(Tok::RParen);
    expect(Tok::Semi);
    Stmt* group=nullptr;
    usize pos=0;
    for (usize j=block->list().size(); j && !group;) {
        Stmt* s=block->list()[--j];
        if (s->kind!=StmtKind::Block || s->is_default) {
            if (directive) break;
            continue;
        }
        for (usize k=0;k<s->list().size();++k)
            if (s->list()[k]->kind==StmtKind::Decl && s->list()[k]->var==v) {
                group=s;
                pos=k;
                break;
            }
    }
    if (!group) fatal(loc,"OpenMP allocate must follow the declaration before any executable statement");
    const bool dynamic=vla_types_.contains(v);
    if (dynamic && (!omp_storage_.contains(v) || !omp_storage_[v].init))
        fatal(loc,"unsupported OpenMP variable-length allocation");
    Type* ty=dynamic ? vla_types_[v] : v->ty;
    Var* handle=new_temp(ulong_type,loc);
    Var* slot=dynamic ? v : new_temp(ptr(ty),loc);
    auto number=[&](i64 n) { return int_lit(n,ulong_type,loc); };
    Expr* bytes=dynamic ? omp_storage_[v].bytes : number(ty->size);
    i64 align=max<i64>(requested,max<u32>(v->align,ty->align));
    Expr* init=assign(var_ref(handle,loc),cast(allocator,ulong_type));
    Expr* alloc=native_c_host_call("omp_aligned_alloc",ptr(void_type),{number(align),bytes,var_ref(handle,loc)},loc);
    if (dynamic) {
        // Keep the existing evaluation order and overflow/null checks of
        // the VLA initializer. Only change which allocator supplies bytes.
        auto& store=omp_storage_[v];
        store.init->b=cast(alloc,slot->ty);
        store.handle=handle;
    } else {
        v->at_ptr=slot;
        omp_storage_[slot]={handle,nullptr,nullptr};
        init=comma(init,assign(var_ref(slot,loc),cast(alloc,slot->ty)));
        Expr* bad=bin(ExprKind::Eq,cmp_type(),var_ref(slot,loc),int_lit(0,slot->ty,loc));
        init=comma(init,select(void_type,bad,native_c_host_call("abort",void_type,{},loc),
                              cast(number(0),void_type),loc));
        // Destruction is in reverse order. The free must follow any
        // destructor or cleanup belonging to this object.
        auto at=live_.end();
        auto end=fn_->locals.begin()+locals_before;
        auto first=std::find(fn_->locals.begin(),end,v);
        for (auto it=live_.begin();it!=live_.end();++it)
            if (it->v==v || (directive && !it->v->is_temp && std::find(first,end,it->v)!=end)) {
                at=it;
                break;
            }
        live_.insert(at,LiveObj{slot,depth(),false,true});
    }
    group->list().insert(group->list().begin()+pos,expr_stmt(init,loc));
}
