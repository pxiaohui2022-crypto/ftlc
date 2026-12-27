// MIT License, see LICENSE
// Included by parse_decls.cpp. Clause names are local to the declaration
// that follows, including a prototype with different parameter spellings.
struct Parser::SimdDirective {
    struct Clause {
        Token id;
        char kind;
        i64 value;
        usize stride_at;
    };
    Vec<Clause> clauses;
    OmpSimdDecl* decl;
    SimdDirective* next;
};

void Parser::omp_declare_simd() {
    SimdDirective* first = nullptr;
    do {
        auto* d = arena().make<OmpSimdDecl>();
        d->loc = next().loc();
        first = arena().make<SimdDirective>(SimdDirective{{}, d, first});
        auto number = [&]() {
            Expr* e = rvalue(assignment());
            i64 v;
            if (!e->ty->is_integer() || !constant_int(e, &v))
                fatal(e->loc, "expected integer constant in OpenMP declare simd");
            return v;
        };
        auto named = [&](const char* name) { return tok_named(pos_, name); };
        while (!named("__ftl.omp.declare.end")) {
            if (named("inbranch") || named("notinbranch")) {
                if (d->branch) fatal(peek().loc(), "repeated OpenMP declare simd branch clause");
                d->branch = named("inbranch") ? 'M' : 'N';
                next();
            } else if (named("simdlen")) {
                if (d->length) fatal(peek().loc(), "repeated OpenMP simdlen");
                next();
                expect(Tok::LParen);
                i64 n = number();
                if (n <= 0 || n > UINT32_MAX) fatal(d->loc, "expected positive OpenMP simdlen");
                d->length = u32(n);
                expect(Tok::RParen);
            } else {
                char kind = named("linear") ? 'l' : named("uniform") ? 'u' : named("aligned") ? 'a' : 0;
                if (!kind) fatal(peek().loc(), "unsupported OpenMP declare simd clause");
                next();
                expect(Tok::LParen);
                bool wrapped = kind == 'l' && named("val") && peek(1).kind == Tok::LParen;
                if (wrapped) { next(); next(); }
                Vec<Token> ids;
                do { ids.push_back(expect(Tok::Ident)); } while (accept(Tok::Comma));
                if (wrapped) expect(Tok::RParen);
                i64 value = kind == 'a' ? 0 : 1;
                usize stride = 0;
                if (kind != 'u' && accept(Tok::Colon)) {
                    auto step = [&] {
                        // A parameter shadows a file-scope constant of the
                        // same name. Bind a bare name once the prototype is known.
                        if (kind == 'l' && is(Tok::Ident) && peek(1).kind == Tok::RParen) {
                            stride = pos_;
                            next();
                        } else value = number();
                    };
                    auto step_modifier = [&] {
                        if (!named("step")) fatal(peek().loc(), "expected OpenMP step modifier");
                        next();
                        expect(Tok::LParen);
                        step();
                        expect(Tok::RParen);
                    };
                    if (kind == 'l' && !wrapped && named("val")) {
                        next();
                        if (accept(Tok::Comma)) step_modifier();
                    } else if (kind == 'l' && !wrapped && named("step") && peek(1).kind == Tok::LParen) {
                        step_modifier();
                        if (accept(Tok::Comma)) {
                            if (!named("val")) fatal(peek().loc(), "expected OpenMP val modifier");
                            next();
                        }
                    } else step();
                    if ((kind == 'a' && (value <= 0 || value > UINT32_MAX)) || (kind == 'l' && !value))
                        fatal(d->loc, "invalid OpenMP declare simd alignment or linear step");
                }
                expect(Tok::RParen);
                for (auto t : ids) first->clauses.push_back({t, kind, value, stride});
            }
            if (accept(Tok::Comma) && named("__ftl.omp.declare.end"))
                fatal(d->loc, "trailing comma in OpenMP declare simd");
        }
        next();
    } while (tok_named(pos_, "__ftl.omp.declare.simd"));
    Override context(pending_simd_, first);
    top_level();
    if (pending_simd_) fatal(first->decl->loc, "OpenMP declare simd requires a function declaration");
}

void Parser::attach_declare_simd(Func* f, const Vec<Var*>& params) {
    auto find_param = [&](u32 name, SrcLoc loc) {
        for (usize k = 0; k < params.size(); ++k) if (params[k]->name == name) return k;
        fatal(loc, "OpenMP declare simd expects a function parameter");
    };
    for (; pending_simd_; pending_simd_ = pending_simd_->next) {
        OmpSimdDecl* d = pending_simd_->decl;
        if (f->ty->variadic || f->ty->params.size() != params.size())
            fatal(d->loc, "unsupported OpenMP declare simd function signature");
        d->params.resize(params.size());
        UnorderedSet<u32> aligned;
        for (const auto& c : pending_simd_->clauses) {
            usize k = find_param(c.id.sym, c.id.loc());
            auto& p = d->params[k];
            Type* type = params[k]->ty;
            if (c.kind == 'a') {
                if (!type->is_ptr() || !aligned.insert(c.id.sym).second)
                    fatal(c.id.loc(), "invalid or repeated OpenMP aligned parameter");
                p.align = u32(c.value);
                continue;
            }
            if (p.kind != 'v') fatal(c.id.loc(), "conflicting OpenMP declare simd parameter clauses");
            p.kind = c.kind;
            if (p.kind == 'l') {
                if (!type->is_integer() && !type->is_ptr())
                    fatal(c.id.loc(), "OpenMP linear requires a pointer or integer parameter");
                i64 value = c.value;
                if (c.stride_at) {
                    Override at(pos_, c.stride_at);
                    for (usize j = 0; j < params.size(); ++j)
                        if (params[j]->name == peek().sym) p.stride = int(j);
                    if (p.stride < 0) {
                        Expr* e = rvalue(assignment());
                        if (!e->ty->is_integer() || !constant_int(e, &value))
                            fatal(e->loc, "expected uniform parameter or constant OpenMP linear step");
                    }
                }
                if (__builtin_mul_overflow(value, i64(type->is_ptr() ? type->base->size : 1), &p.step) || !p.step)
                    fatal(c.id.loc(), "invalid OpenMP linear step");
            }
        }
        for (const auto& p : d->params) if (p.stride >= 0) {
            if (d->params[p.stride].kind != 'u' || !params[p.stride]->ty->is_integer())
                fatal(d->loc, "OpenMP linear step parameter must be a uniform integer");
        }
        if (d->length) {
            Type* t = f->ty->base;
            if (t->kind == TypeKind::Void)
                for (usize k = 0; k < params.size(); ++k)
                    if (d->params[k].kind == 'v') { t = params[k]->ty; break; }
            // The GNU ABI has no clone for arbitrary positive lengths.
            // Keep the scalar function available when the hint cannot fit.
            if (d->length == 1 || (d->length & (d->length - 1)) || d->length > (t->size == 8 ? 32 : 64)) {
                warning(Warn::Attributes, d->loc, "unsupported OpenMP declare simd length {}", d->length);
                continue;
            }
        }
        d->next = f->declare_simd;
        f->declare_simd = d;
    }
}
