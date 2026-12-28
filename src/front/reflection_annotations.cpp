// MIT License, see LICENSE
// Included by sema_reflection.cpp inside the parser namespace.

Expr* Parser::meta_make_annotation(i64 constant, SrcLoc loc) {
    Type* t = meta_entities_[usize(constant - 1)].owner;
    meta_annotation_locations_.push_back(loc);
    return reflect_entity({MetaKind::Annotation, t, meta_annotation_locations_.size(), nullptr, constant}, loc);
}

void Parser::meta_forbid_annotations(usize from, usize to, const char* reason) {
    if (in_runtime() || lx_.annotation_tokens.empty()) return;
    auto it = std::ranges::lower_bound(lx_.attrs, from, {}, &LexResult::AttrRec::at);
    for (; it != lx_.attrs.end() && it->at <= to; ++it)
        if (it->annotation) fatal(lx_.annotation_tokens[it->annotation - 1].front().loc(), "{}", reason);
}

void Parser::meta_named_annotations(MetaEntity subject, u32 name, usize from, usize to) {
    if (in_runtime() || in_pattern_) return;
    meta_declaration_annotations(subject, from);
    if (!name || to <= from) return;
    // A postfix annotation follows the declarator-id, before the parameter
    // list or array bounds. Do not take attributes of parameter declarations.
    auto it = std::ranges::lower_bound(lx_.attrs, from + 1, {}, &LexResult::AttrRec::at);
    for (; it != lx_.attrs.end() && it->at <= to; ++it) {
        if (!it->annotation || it->at >= toks_.size()) continue;
        const Token& prev = toks_[it->at - 1];
        if (prev.kind != Tok::Ident || (prev.sym != name && (subject.kind != MetaKind::Function
            || interner().name(prev.sym) != last_name(interner().name(name))))) continue;
        if (subject.kind == MetaKind::Function && toks_[it->at].kind != Tok::LParen) continue;
        meta_declaration_annotations(subject, it->at);
        break;
    }
}

void Parser::meta_parameter_annotations(Func* f, const Vec<Var*>& params) {
    for (usize i = f->hidden; i < params.size(); ++i) {
        Var* v = params[i];
        auto it = meta_parameter_sites_.find(v);
        if (it == meta_parameter_sites_.end()) continue;
        auto [from, to] = it->second;
        MetaEntity param = reflected_function(f);
        param.kind = MetaKind::Parameter;
        param.index = i - f->hidden;
        meta_named_annotations(param, v->name, from, to);
        // One function parameter collects all declarations. Its variable is
        // specific to the definition and shares only that site's annotations.
        MetaEntity var{MetaKind::Variable, void_type};
        var.variable = v;
        var.function = f;
        meta_named_annotations(var, v->name, from, to);
    }
}

void Parser::meta_declaration_annotations(MetaEntity subject, usize at) {
    if (in_runtime() || in_pattern_) return;
    auto r = std::ranges::lower_bound(lx_.attrs, at, {}, &LexResult::AttrRec::at);
    Vec<u32> sites;
    for (; r != lx_.attrs.end() && r->at == at; ++r)
        if (r->annotation) sites.push_back(r->annotation);
    if (sites.empty()) return;
    i64 id = reflect_entity(subject, toks_[at].loc())->ival;
    const void* owner = subject.owner;
    if (subject.kind == MetaKind::Type && subject.index) {
        if (auto it = meta_alias_owners_.find(subject.index); it != meta_alias_owners_.end())
            owner = it->second;
        else if (auto it = meta_local_aliases_.find(subject.index); it != meta_local_aliases_.end())
            owner = it->second;
    }
    if (subject.kind == MetaKind::Variable && meta_specialization_args_.contains(subject.variable))
        owner = subject.variable;
    if (subject.function && (subject.kind != MetaKind::Function || subject.function->tmpl_inst))
        owner = subject.function;
    for (u32 site : sites) {
        // The same declaration may introduce multiple entities. An annotation
        // applies to all of them but each instantiation has a distinct identity.
        Vec<Expr*> values;
        for (const auto& instance : meta_annotation_sites_[site])
            if (instance.first == owner) values = instance.second;
        if (values.empty()) {
            SavedState saved = save();
            usize mark = temps_.size();
            if (!fn_) fn_ = global_init_func();
            const auto& tk = lx_.annotation_tokens[site - 1];
            usize start = push_synthetic(tk);
            pos_ = start;
            do {
                SrcLoc at = expect(Tok::Assign).loc();
                Vec<Expr*> expressions;
                if (!expand_pack(expressions)) expressions.push_back(conditional());
                for (Expr* e : expressions) {
                    i64 value = const_int(reflect_constant_expr(e, e->loc));
                    values.push_back(meta_make_annotation(value, at));
                }
            } while (accept(Tok::Comma) && !is(Tok::Eof));
            if (!is(Tok::Eof)) fatal(peek().loc(), "invalid annotation");
            restore(saved);
            temps_.resize(mark);
            drop_synthetic(start, tk.size() + 1);
            meta_annotation_sites_[site].push_back({owner, values});
        }
        auto& result = meta_annotations_[id];
        for (Expr* a : values)
            if (!contains(result, a)) result.push_back(a);
    }
}

Expr* Parser::meta_annotations_of(i64 subject, i64 filter, SrcLoc loc) {
    MetaEntity m = meta_entities_[usize(subject - 1)];
    if (m.kind == MetaKind::DataSpec || m.kind == MetaKind::Annotation || m.kind == MetaKind::Value
        || m.kind == MetaKind::Object || m.kind == MetaKind::Template)
        fatal(loc, "expected a declaration or base for annotations_of");
    if (m.kind == MetaKind::Type && !m.index) {
        m.owner = Types::unqual(m.owner);
        if (m.owner->is_struct() && m.owner->sd->lazy) complete_grown(m.owner);
        subject = reflect_entity(m, loc)->ival;
    }
    auto remove_const = [](Type* t) { return Types::qual(Types::unqual(t), u8(t->cv & ~Type::cv_const)); };
    Type* type = nullptr;
    if (filter != -1) {
        if (filter <= 0 || u64(filter) > meta_entities_.size()
            || meta_entities_[usize(filter - 1)].kind != MetaKind::Type)
            fatal(loc, "expected a reflected annotation type");
        Type* t = meta_entities_[usize(filter - 1)].owner;
        complete_grown(t);
        if (t->kind == TypeKind::Void || (!t->size && t->kind != TypeKind::Func)
            || (t->is_struct() && !t->sd->complete)) fatal(loc, "expected a complete annotation type");
        type = remove_const(t);
    }
    Vec<Expr*> values;
    auto it = meta_annotations_.find(subject);
    if (it != meta_annotations_.end())
        for (Expr* a : it->second)
            if (!type || same_type_cv(type, remove_const(meta_entities_[usize(a->ival - 1)].owner))) values.push_back(a);
    meta_ranges_.push_back(std::move(values));
    return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
}
