// MIT License, see LICENSE
#include "front/native_omp_match.h"

// Keep variants on the resolved declaration. Names alone do not distinguish
// overloads, local pointer variables, or functions in different namespaces.
struct Parser::VariantDirective {
    OmpMatch match;
    Func* target = nullptr;
    VariantDirective* next = nullptr;
    struct Adjust { Token id; bool device, address; };
    Vec<Adjust> adjustments;
    Vec<usize> mapped, mapped_addr;
    struct Append { int mask; String preference; };
    Vec<Append> append;
    Vec<u32> names;
    SrcLoc loc{};
    u32 ns = 0;
};

void Parser::omp_declare_variant() {
    Token marker = next();
    StringView op = interner().name(marker.sym);
    if (op == "__ftl.omp.variant.end") {
        if (omp_regions_.empty() || omp_regions_.back()->ns != cur_ns_)
            fatal(marker.loc(), "OpenMP end declare variant in a different scope");
        omp_regions_.pop_back();
        return;
    }
    bool region = op == "__ftl.omp.variant.begin";
    auto* d = arena().make<VariantDirective>();
    d->loc = marker.loc();
    d->ns = cur_ns_;
    auto named = [&](const char* s) { return tok_named(pos_,s); };
    if (!region) {
        expect(Tok::LParen);
        int q = cxx() ? skip_qualifiers() : qual_none;
        Token id = expect(Tok::Ident);
        const Entry* e = lookup_q(q,id.sym);
        if (!e || e->kind != EntryKind::Func)
            fatal(id.loc(),"expected a declared OpenMP variant function");
        d->target = static_cast<Func*>(e->p);
        expect(Tok::RParen);
    }
    OmpMatch& m = d->match;
    while (!named("__ftl.omp.variant.done")) {
        if (named("adjust_args")) {
            next();
            expect(Tok::LParen);
            bool device = named("need_device_ptr");
            bool address = cxx() && named("need_device_addr");
            if (!device && !address && !named("nothing")) fatal(d->loc, "invalid OpenMP argument adjustment");
            next();
            expect(Tok::Colon);
            do {
                Token id = expect(Tok::Ident);
                for (auto a : d->adjustments) if (a.id.sym == id.sym)
                    fatal(id.loc(), "repeated OpenMP argument adjustment");
                d->adjustments.push_back({id,device,address});
            } while (accept(Tok::Comma));
            expect(Tok::RParen);
            continue;
        }
        if (named("append_args")) {
            if (!d->append.empty()) fatal(d->loc,"duplicate OpenMP append_args");
            next();
            expect(Tok::LParen);
            do {
                expect(Tok::LParen);
                VariantDirective::Append op{int(expect(Tok::IntLit).ival),{}};
                while (accept(Tok::Comma)) {
                    i64 code=const_int(assignment());
                    op.preference+=char(128);
                    op.preference+=char(code>=1 && code<=7 ? code : 129);
                    op.preference+=char(128);
                    op.preference+=char(0);
                }
                expect(Tok::RParen);
                d->append.push_back(std::move(op));
            } while (is(Tok::LParen));
            expect(Tok::RParen);
            continue;
        }
        constexpr StringView prefix = "__ftl.omp.match.";
        StringView sym = interner().name(expect(Tok::Ident).sym);
        if (!sym.starts_with(prefix)) fatal(d->loc, "invalid OpenMP variant clause");
        m.constructs = String(sym.substr(prefix.size()));
        expect(Tok::LParen);
        m.score = u64(expect(Tok::IntLit).ival);
        expect(Tok::Comma);
        m.device = unsigned(expect(Tok::IntLit).ival);
        expect(Tok::Comma);
        m.compatible = expect(Tok::IntLit).ival != 0;
        expect(Tok::RParen);
        while (is(Tok::Ident) && interner().name(peek().sym).starts_with("__ftl.omp.trait."))
            m.traits.push_back(next().sym);
        auto expression = [&](usize& start, usize& end) {
            expect(Tok::LParen);
            if (accept(Tok::RParen)) return;
            start = pos_;
            end = closer(start-1);
            pos_ = end+1;
        };
        expression(m.condition,m.condition_end);
        expression(m.device_arg,m.device_end);
    }
    next();
    if (!d->adjustments.empty() && m.constructs.find('d') == String::npos)
        fatal(d->loc, "OpenMP adjust_args requires a dispatch selector");
    if (!d->append.empty() && m.constructs.find('d') == String::npos)
        fatal(d->loc, "OpenMP append_args requires a dispatch selector");
    if (region) {
        omp_regions_.push_back(d);
        return;
    }
    d->next = omp_pending_;
    if (d->next) {
        omp_pending_ = d;
        top_level();
        return;
    }
    Override active(omp_pending_,d);
    top_level();
    if (omp_pending_) fatal(d->loc, "OpenMP declare variant requires a function declaration");
}

void Parser::omp_bind_variant(Func* base, Func* variant, const Vec<Var*>& params) {
    auto bind = [&](VariantDirective* d) {
        if (!variant) {
            Func* match = nullptr;
            auto compatible=[&](Func* g) {
                if (!same_type(g->ty->base,base->ty->base)) return false;
                if (d->append.empty()) return same_signature(g->ty,base->ty);
                const Entry* e=lookup(interner().intern("omp_interop_t"));
                if (!e || e->kind!=EntryKind::Type) fatal(d->loc,"OpenMP append_args requires omp_interop_t");
                auto* handle=static_cast<Type*>(e->p);
                Type prefix=*g->ty;
                if (prefix.params.size()!=base->ty->params.size()+d->append.size()) return false;
                for (usize j=0;j<d->append.size();++j) {
                    if (!same_type(Types::unqual(prefix.params.back()),Types::unqual(handle))) return false;
                    prefix.params.pop_back();
                }
                return same_signature(&prefix,base->ty);
            };
            for (Func* g = d->target; g; g = g->next_overload)
                if (compatible(g)) {
                    if (match && g != match) fatal(d->loc, "ambiguous OpenMP variant");
                    match = g;
                }
            if (!match) fatal(d->loc, "incompatible OpenMP variant function type");
            d->target = match;
        } else d->target = variant;
        if (base == d->target || omp_variants_.contains(d->target) || omp_variant_traits_.contains(base))
            fatal(d->loc, "an OpenMP variant cannot also be a base function");
        if (base->is_virtual || d->target->is_virtual || d->target->constexpr_kind == 3)
            fatal(d->loc, "invalid OpenMP variant function");
        auto [it, fresh] = omp_variant_traits_.try_emplace(d->target, d->match.constructs);
        if (!fresh && it->second != d->match.constructs)
            fatal(d->loc, "conflicting construct contexts for OpenMP variant");
        usize first = base->hidden;
        for (usize j=first; j<params.size(); ++j) d->names.push_back(params[j]->name);
        for (auto a : d->adjustments) {
            usize k=0;
            while (k<d->names.size() && d->names[k] != a.id.sym) ++k;
            if (k == d->names.size()) fatal(a.id.loc(), "expected a base function parameter in adjust_args");
            if (a.device) {
                if (!unref(params[k+first]->ty)->is_ptr()) fatal(a.id.loc(), "need_device_ptr requires a pointer parameter");
                d->mapped.push_back(k);
            } else if (a.address) {
                Type* t=params[k+first]->ty;
                if (t->kind!=TypeKind::Ref || t->copy_in)
                    fatal(a.id.loc(),"OpenMP need_device_addr requires a reference parameter");
                d->mapped_addr.push_back(k);
            }
        }
        omp_variants_[base].push_back(d);
    };
    if (variant) {
        auto* d = arena().make<VariantDirective>(*omp_regions_.back());
        for (usize j=omp_regions_.size()-1; j;) {
            auto& parent = omp_regions_[--j]->match;
            d->match.constructs = parent.constructs + d->match.constructs;
            d->match.compatible &= parent.compatible;
            d->match.score += parent.score-1;
            d->match.device |= parent.device;
            for (auto key : parent.traits) d->match.traits.push_back(key);
            if (parent.dynamic()) fatal(d->loc,"nested dynamic OpenMP variant selectors");
        }
        bind(d);
    } else {
        Vec<VariantDirective*> directives;
        while (omp_pending_) {
            directives.push_back(omp_pending_);
            omp_pending_ = omp_pending_->next;
        }
        for (usize j=directives.size(); j;) bind(directives[--j]);
    }
}

Stmt* Parser::omp_dispatch_statement(StringView op) {
    SrcLoc loc = next().loc();
    Dispatch site;
    site.mode = op == "__ftl.omp.dispatch.base" ? -1 : op == "__ftl.omp.dispatch.select" ? 1 : 0;
    expect(Tok::LParen);
    while (!accept(Tok::RParen)) {
        Token t = expect(Tok::Ident);
        const Entry* e = lookup(t.sym);
        Var* v = e && e->kind == EntryKind::Var ? static_cast<Var*>(e->p) : nullptr;
        if (!v || (!unref(v->ty)->is_ptr() && unref(v->ty)->kind != TypeKind::Array))
            fatal(t.loc(), "expected a pointer or array in OpenMP dispatch is_device_ptr");
        site.pointers.push_back(v);
    }
    auto list=[&](Vec<Var*>& vars,bool interop) {
        expect(Tok::LParen);
        while (!accept(Tok::RParen)) {
            Token t=expect(Tok::Ident);
            const Entry* e=lookup(t.sym);
            if (!e || e->kind!=EntryKind::Var) fatal(t.loc(),"expected an OpenMP dispatch variable");
            auto* v=static_cast<Var*>(e->p);
            if (interop) {
                auto* type=lookup(interner().intern("omp_interop_t"));
                if (!type || type->kind!=EntryKind::Type ||
                    !same_type(Types::unqual(unref(v->ty)),Types::unqual(static_cast<Type*>(type->p))))
                    fatal(t.loc(),"expected omp_interop_t in OpenMP dispatch interop");
            }
            vars.push_back(v);
        }
    };
    list(site.addresses,false);
    list(site.ranges,false);
    list(site.handles,true);
    expect(Tok::LParen);
    if (!accept(Tok::RParen)) {
        auto* e=lookup(expect(Tok::Ident).sym);
        if (!e || e->kind!=EntryKind::Var) fatal(loc,"invalid OpenMP dispatch device");
        site.device=static_cast<Var*>(e->p);
        expect(Tok::RParen);
    }
    if (starts_decl()) fatal(loc, "a declaration cannot be an OpenMP dispatch statement");
    usize k = pos_, call = pos_;
    bool assigned = false;
    while (k < toks_.size() && toks_[k].kind != Tok::Semi) {
        Tok t = toks_[k].kind;
        if (t == Tok::Eof) fatal(loc,"missing OpenMP dispatch statement");
        if (t == Tok::Assign && !assigned) {
            assigned = true;
            call = k+1;
        } else if (t == Tok::Comma || t == Tok::Assign || (t >= Tok::PlusEq && t <= Tok::ShrEq))
            fatal(loc, "expected a call or assignment of a call in OpenMP dispatch");
        if (t == Tok::Lt && k > call && toks_[k-1].kind == Tok::Ident)
            if (usize n = angle_end(k+1)) { k = n; continue; }
        k = opens(t) ? closer(k)+1 : k+1;
    }
    // An expression ending in a call is not necessarily a call. Permit
    // postfix object designators, qualified names and explicit template ids.
    for (usize j = call; j < k;) {
        Tok t = toks_[j].kind;
        if (t == Tok::Lt && j > call && toks_[j-1].kind == Tok::Ident)
            if (usize n = angle_end(j+1)) { j = n; continue; }
        if (opens(t)) {
            usize next = closer(j)+1;
            if (next == k && (t != Tok::LParen || j == call))
                fatal(loc,"expected a target call in OpenMP dispatch");
            j = next;
            continue;
        }
        if ((t >= Tok::Plus && t <= Tok::ShrEq) || t == Tok::Question || t == Tok::Colon)
            fatal(loc, "expected a target call in OpenMP dispatch");
        ++j;
    }
    site.end = k;
    Override active(omp_dispatch_,&site);
    Stmt* stmt=statement_inner();
    if (site.mode>0 && !site.handles.empty() && !site.matched)
        fatal(loc,"OpenMP dispatch interop requires a matching variant with append_args");
    return stmt;
}

// Dispatch-supplied handles are borrowed in list order. Only the suffix
// not provided by the caller belongs to this invocation. libgomp expects
// a vector of addresses of handle slots for both init and destroy.
Expr* Parser::omp_append_args(VariantDirective* d,Dispatch& site,Vec<Expr*>& args,usize sret,SrcLoc loc,Expr*& before) {
    usize total=d->append.size(), supplied=site.handles.size();
    usize first=d->target->ty->params.size()-total;
    if (supplied>total || first<sret || first-sret>args.size())
        fatal(loc,"invalid OpenMP append_args call");
    usize count=total-supplied;
    auto insert=[&](usize j,Expr* e) { args.insert(args.begin()+(first-sret+j),e); };
    for (usize j=0;j<supplied;++j) insert(j,use_var(site.handles[j],loc));
    if (!count) return call_func_args(d->target,args,sret,loc);
    auto number=[&](i64 v){return int_lit(v,int_type,loc);};
    auto table=[&](Type* ty) { return new_temp(Types::array(ty,count),loc); };
    Var* slots=table(ptr(void_type));
    Var* flags=table(int_type);
    Var* prefs=nullptr;
    Type* preference=ptr(Types::qual(char_type,Type::cv_const));
    for (usize j=supplied;j<total;++j)
        if (!d->append[j].preference.empty()) { prefs=table(preference); break; }
    Expr* setup=nullptr;
    for (usize j=supplied;j<total;++j) {
        auto set=[&](Var* v,Expr* value) {
            Expr* cell=index(var_ref(v,loc),number(j-supplied),loc);
            setup=comma(setup,assign(cell,value));
        };
        Var* handle=new_temp(Types::unqual(d->target->ty->params[first+j]),loc);
        insert(j,var_ref(handle,loc));
        set(slots,cast(addr_of(var_ref(handle,loc)),ptr(void_type)));
        set(flags,number(d->append[j].mask));
        if (prefs) {
            const String& s=d->append[j].preference;
            set(prefs,cast(s.empty() ? number(0) : decay(str_literal(s,loc)),preference));
        }
    }
    auto operation=[&](bool init) {
        auto array_arg=[&](Var* v) {
            return v ? cast(decay(var_ref(v,loc)),ptr(void_type)) : cast(number(0),ptr(void_type));
        };
        return native_c_host_call("GOMP_interop",void_type,{
            site.device ? var_ref(site.device,loc) : number(-5),
            number(init ? count : 0),array_arg(init ? slots : nullptr),
            array_arg(init ? flags : nullptr),array_arg(init ? prefs : nullptr),
            number(0),array_arg(nullptr),number(init ? 0 : count),array_arg(init ? nullptr : slots),
            number(0),array_arg(nullptr)},loc);
    };
    setup=comma(setup,operation(true));
    Expr* value=call_func_args(d->target,args,sret,loc);
    bool ref=d->target->ty->base->kind==TypeKind::Ref;
    if (cxx() && native_unwind_context() && !no_exc_check_) {
        Expr* effect=(sret || ref) ? value->a : value;
        Vec<Expr*> edges;
        calls_in(value,edges,true);
        Var* active=nullptr;
        UnorderedSet<Expr*> seen;
        for (auto* edge:edges) if (native_throwing_call(edge->fn) && seen.insert(edge).second) {
            Expr* cleanup=operation(false);
            if (edge!=effect) {
                // A throwing actual argument may share its call node
                // across dynamic variant arms. Release only the slots of
                // the chosen arm, and only after its init has completed.
                if (!active) {
                    active=new_temp(int_type,loc);
                    before=comma(before,assign(var_ref(active,loc),number(0)));
                    setup=comma(setup,assign(var_ref(active,loc),number(1)));
                }
                cleanup=if_flag(active,cleanup,loc);
            }
            edge->b=comma(cleanup,edge->b ? edge->b : exc_cleanup());
            enable_native_cleanup(edge->fn);
        }
    }
    Expr* release=operation(false);
    if (value->ty==void_type) return comma(setup,comma(value,release));
    if (sret) {
        // call_func_args has already materialized the aggregate in a
        // temporary and returned (call, temporary).
        if (value->kind!=ExprKind::Comma) fatal(loc,"unsupported OpenMP variant aggregate return");
        return comma(setup,comma(value->a,comma(release,value->b)));
    }
    if (ref) value=addr_of(value);
    Var* result=new_temp(Types::unqual(value->ty),loc);
    Expr* save=assign(var_ref(result,loc),value);
    Expr* ready=comma(setup,comma(save,comma(release,var_ref(result,loc))));
    return ref ? deref(ready,loc) : ready;
}

Expr* Parser::omp_variant_call(Func* f, Vec<Expr*>& args, usize sret, SrcLoc loc) {
    // Only the target call has the dispatch trait, not calls made to compute
    // its arguments. Overload resolution and default arguments use the base.
    Dispatch* dispatch = omp_dispatch_ && pos_ == omp_dispatch_->end ? omp_dispatch_ : nullptr;
    if (dispatch && dispatch->mode < 0) return call_func_args(f,args,sret,loc);
    String active = omp_context_ ? *omp_context_ : String{};
    if (!active.starts_with("t"))
        if (auto it=omp_variant_traits_.find(fn_); it!=omp_variant_traits_.end()) active = it->second + active;
    if (dispatch && dispatch->mode) active += 'd';
    struct Candidate { VariantDirective* d; u64 rank; };
    Vec<Candidate> candidates;
    for (auto* d : omp_variants_.at(f))
        if (u64 rank = d->match.rank(active)) candidates.push_back({d,rank});
    if (candidates.empty()) return call_func_args(f,args,sret,loc);
    for (auto& a : candidates) for (const auto& b : candidates)
        if (a.d->match.less_specific(b.d->match)) a.rank = 0;
    stable_sort(candidates, [](const Candidate& a, const Candidate& b){ return a.rank > b.rank; });
    auto listed = [&](Expr* e,const Vec<Var*>& list) {
        if (e->kind==ExprKind::Deref && e->a->kind==ExprKind::Var && e->a->var->ty->kind==TypeKind::Ref) e=e->a;
        return e->kind==ExprKind::Var && contains(list,e->var);
    };
    Vec<bool> device;
    for (usize j=0; j<args.size(); ++j) device.push_back(dispatch && listed(args[j],dispatch->pointers));
    Expr* before = nullptr;
    auto invoke = [&](VariantDirective* d) {
        Vec<Expr*> actual = args;
        if (!d) return call_func_args(f,actual,sret,loc);
        use(d->target);
        if (dispatch && dispatch->mode>0) {
            if (dispatch->handles.size()>d->append.size())
                fatal(loc,"too many OpenMP dispatch interop handles for append_args");
            dispatch->matched=true;
        }
        for (usize j : d->mapped) if (!device[j]) {
            Expr* id = native_c_host_call("omp_get_default_device",int_type,{},loc);
            Expr* value = cast(rvalue(actual[j]),ptr(void_type));
            Type* param=f->ty->params[j+sret];
            actual[j]=cast(native_c_host_call("omp_get_mapped_ptr",ptr(void_type),{value,id},loc),unref(param));
            if (param->kind==TypeKind::Ref) {
                Var* tmp=new_temp(Types::unqual(unref(param)),loc);
                actual[j]=comma(assign(var_ref(tmp,loc),actual[j]),var_ref(tmp,loc));
                actual[j]->lv_comma=true;
            }
        }
        for (usize j : d->mapped_addr) {
            Expr* x=actual[j];
            if (dispatch && listed(x,dispatch->addresses)) continue;
            Expr* id=native_c_host_call("omp_get_default_device",int_type,{},loc);
            Expr* p=cast(addr_of(x),ptr(void_type));
            Expr* save=nullptr;
            Expr* covered=nullptr;
            if (dispatch && !dispatch->ranges.empty()) {
                Var* addr=new_temp(p->ty,loc);
                save=assign(var_ref(addr,loc),p);
                p=var_ref(addr,loc);
                // Unsigned deltas avoid forming an address beyond the end
                // of the range. A whole reference must fit, not just byte 0.
                Expr* bytes=int_lit(x->ty->size,ulong_type,loc);
                for (usize k=0;k<dispatch->ranges[0]->ty->count;++k) {
                    Expr* offset=int_lit(k,long_type,loc);
                    Expr* lo=index(var_ref(dispatch->ranges[0],loc),offset,loc);
                    Expr* size=index(var_ref(dispatch->ranges[1],loc),offset,loc);
                    Expr* delta=bin(ExprKind::Sub,ulong_type,cast(p,ulong_type),cast(lo,ulong_type));
                    Expr* bound=bin(ExprKind::Sub,ulong_type,size,bytes);
                    Expr* fits=bin(ExprKind::LogAnd,cmp_type(),bin(ExprKind::Ge,cmp_type(),size,bytes),
                                   bin(ExprKind::Le,cmp_type(),delta,bound));
                    covered=covered ? bin(ExprKind::LogOr,cmp_type(),covered,fits) : fits;
                }
            }
            Expr* mapped=native_c_host_call("omp_get_mapped_ptr",ptr(void_type),{p,id},loc);
            if (covered) mapped=comma(save,select(ptr(void_type),covered,p,mapped,loc));
            actual[j]=deref(cast(mapped,ptr(x->ty)),loc);
        }
        if (!d->append.empty()) {
            if (!dispatch) fatal(loc,"OpenMP append_args requires a dispatch call");
            return omp_append_args(d,*dispatch,actual,sret,loc,before);
        }
        return call_func_args(d->target,actual,sret,loc);
    };
    if (!candidates.front().d->match.dynamic()) {
        Expr* selected=invoke(candidates.front().d);
        return comma(before,selected);
    }
    usize n = 0;
    while (n<candidates.size() && candidates[n].d->match.dynamic()) ++n;
    Vec<Var*> bindings(args.size(),nullptr);
    // Materialize parameters used by selectors once. The chosen arm and
    // every guard must see the same value even for a call such as f(i++).
    for (usize k=0; k<n; ++k) {
        auto& d = *candidates[k].d;
        auto bind = [&](usize i, usize end) {
            for (; i<end; ++i) if (toks_[i].kind==Tok::Ident)
                for (usize j=0; j<d.names.size() && j<args.size(); ++j) {
                    if (bindings[j] || d.names[j] != toks_[i].sym) continue;
                    Type* t = f->ty->params[j+sret];
                    if (!t->is_scalar()) fatal(loc,"OpenMP selector requires a scalar argument");
                    Var* tmp = bindings[j] = new_temp(Types::unqual(t),loc);
                    before = comma(before,assign(var_ref(tmp,loc),args[j]));
                    args[j] = var_ref(tmp,loc);
                }
        };
        bind(d.match.condition,d.match.condition_end);
        bind(d.match.device_arg,d.match.device_end);
    }
    Vec<Expr*> tests;
    for (usize k=0; k<n; ++k) {
        auto& d = *candidates[k].d;
        SavedState st = save();
        push_floor_scope();
        cur_ns_ = d.ns;
        for (usize j=0; j<d.names.size() && j<bindings.size(); ++j)
            if (bindings[j] && d.names[j]) declare(d.names[j],EntryKind::Var,bindings[j],0,loc);
        auto expression = [&](usize a, usize b) {
            pos_ = a;
            Expr* e = rvalue(assignment());
            if (pos_ != b) fatal(d.loc,"malformed OpenMP selector expression");
            return e;
        };
        Expr* test = nullptr;
        if (d.match.device_end) {
            Expr* arg = expression(d.match.device_arg,d.match.device_end);
            if (!arg->ty->is_integer()) fatal(d.loc, "OpenMP device number must be an integer");
            Expr* id = native_c_host_call("omp_get_initial_device",int_type,{},loc);
            Var* tmp = new_temp(int_type,loc);
            Expr* local = bin(ExprKind::LogOr,cmp_type(),
                bin(ExprKind::Eq,cmp_type(),var_ref(tmp,loc),int_lit(-1,int_type,loc)),
                bin(ExprKind::Eq,cmp_type(),var_ref(tmp,loc),id));
            test = comma(assign(var_ref(tmp,loc),arg),local);
        }
        if (d.match.condition_end) {
            Expr* e = condition(expression(d.match.condition,d.match.condition_end));
            test = test ? bin(ExprKind::LogAnd,cmp_type(),test,e) : e;
        }
        pop_scope();
        restore(st);
        tests.push_back(test);
    }
    Expr* result = invoke(n == candidates.size() ? nullptr : candidates[n].d);
    while (n) {
        --n;
        Expr* arm = invoke(candidates[n].d);
        result = select(result->ty,tests[n],arm,result,loc);
    }
    return comma(before,result);
}
