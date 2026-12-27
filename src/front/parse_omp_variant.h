// MIT License, see LICENSE
#include "front/native_omp_match.h"

// Keep variants on the resolved declaration. Names alone do not distinguish
// overloads, local pointer variables, or functions in different namespaces.
struct Parser::VariantDirective {
    OmpMatch match;
    Func* target = nullptr;
    VariantDirective* next = nullptr;
    struct Adjust { Token id; bool device; };
    Vec<Adjust> adjustments;
    Vec<usize> mapped;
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
            if (!device && !named("nothing")) fatal(d->loc, "invalid OpenMP argument adjustment");
            next();
            expect(Tok::Colon);
            do {
                Token id = expect(Tok::Ident);
                for (auto a : d->adjustments) if (a.id.sym == id.sym)
                    fatal(id.loc(), "repeated OpenMP argument adjustment");
                d->adjustments.push_back({id,device});
            } while (accept(Tok::Comma));
            expect(Tok::RParen);
            continue;
        }
        if (named("append_args")) fatal(d->loc, "OpenMP append_args requires interop support");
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
            for (Func* g = d->target; g; g = g->next_overload)
                if (same_signature(g->ty,base->ty) && same_type(g->ty->base,base->ty->base)) {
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
                if (!params[k+first]->ty->is_ptr()) fatal(a.id.loc(), "need_device_ptr requires a pointer parameter");
                d->mapped.push_back(k);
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
    return statement_inner();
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
    auto mapped = [&](usize j) {
        return dispatch && args[j]->kind == ExprKind::Var && contains(dispatch->pointers,args[j]->var);
    };
    Vec<bool> device;
    for (usize j=0; j<args.size(); ++j) device.push_back(mapped(j));
    auto invoke = [&](VariantDirective* d) {
        Vec<Expr*> actual = args;
        if (!d) return call_func_args(f,actual,sret,loc);
        use(d->target);
        for (usize j : d->mapped) if (!device[j]) {
            Expr* id = native_c_host_call("omp_get_default_device",int_type,{},loc);
            Expr* value = cast(rvalue(actual[j]),ptr(void_type));
            actual[j] = cast(native_c_host_call("omp_get_mapped_ptr",ptr(void_type),{value,id},loc),
                             f->ty->params[j+sret]);
        }
        return call_func_args(d->target,actual,sret,loc);
    };
    if (!candidates.front().d->match.dynamic()) return invoke(candidates.front().d);
    usize n = 0;
    while (n<candidates.size() && candidates[n].d->match.dynamic()) ++n;
    Vec<Var*> bindings(args.size(),nullptr);
    Expr* before = nullptr;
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
