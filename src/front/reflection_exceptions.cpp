// MIT License, see LICENSE
// Included by sema_reflection.cpp.

Type* Parser::meta_exception_type(SrcLoc loc) {
    if (meta_exception_) return meta_exception_;
    u32 sym = interner().intern("__ftl_meta_exception");
    need_decl(sym);
    Type* t = typedef_named(sym);
    if (!t || !t->is_class()) fatal(loc, "std::meta::exception requires <meta>");
    complete_grown(t);
    return meta_exception_ = t;
}

Expr* Parser::make_meta_exception(SrcLoc loc) {
    Type* t = meta_exception_type(loc);
    bool brace = accept(Tok::LBrace);
    if (!brace) expect(Tok::LParen);
    Expr* text = assignment();
    if (Types::unqual(text->ty) == t) {
        expect(brace ? Tok::RBrace : Tok::RParen);
        return text;
    }
    expect(Tok::Comma);
    Expr* origin = assignment();
    if (Types::unqual(origin->ty) != meta_info_) fatal(loc, "expected std::meta::info");
    Expr* site = accept(Tok::Comma) ? assignment() : nullptr;
    expect(brace ? Tok::RBrace : Tok::RParen);
    if (site && Types::unqual(site->ty) != typedef_named(interner().intern("source_location")))
        fatal(loc, "expected std::source_location");
    Type* input = Types::unqual(text->ty);
    if (input != meta_text_type(false, loc) && input != meta_text_type(true, loc)) {
        Type* c = input->kind == TypeKind::Array || input->is_ptr() ? input->base : nullptr;
        if (!c || (Types::unqual(c) != char_type && Types::unqual(c) != char8_type))
            fatal(loc, "expected a string_view or u8string_view message");
        text = rvalue(text);
    }
    Expr* args = mk(ExprKind::InitList, void_type, loc);
    args->args().push_back(origin);
    if (site) args->args().push_back(site);
    Expr* e = mk(ExprKind::Reflection, t, loc);
    e->ival = interner().intern("#exception");
    e->a = text;
    e->b = args;
    return e;
}

// Only domain failures of reflection operations are catchable. Malformed
// syntax and errors in the arguments retain their normal diagnostics.
Expr* Parser::meta_failure(SrcLoc loc, StringView reason, StringView query) {
    String message(reason);
    if (!query.empty()) {
        usize slot = message.find("{}");
        if (slot != String::npos) message.replace(slot, 2, query);
    }
    if (!meta_failure_) fatal(loc, "{}", message);
    *meta_failure_ = std::move(message);
    return mk(ExprKind::Reflection, void_type, loc);
}

// Create a declaration on demand so from() and the reflection expression
// for the corresponding built-in query designate the same function.
Expr* Parser::meta_query_identity(StringView name, SrcLoc loc) {
    u32 sym = interner().intern(name);
    auto it = meta_query_functions_.find(sym);
    if (it != meta_query_functions_.end()) return reflect_entity(reflected_function(it->second), loc);
    if (name == "current_class" || name == "current_function" || name == "current_namespace") {
        // These queries have declaration identity (including exception::from)
        // but are not addressable. A direct splice evaluates at its use site.
        Func* f = arena().make<Func>();
        f->ty = func(meta_info_, {}, false);
        f->name = sym;
        f->ns = u32(meta_namespace_.value);
        f->constexpr_kind = 3;
        meta_query_functions_[sym] = f;
        return reflect_entity(reflected_function(f), loc);
    }
    ReflectionTrait kind = reflection_trait(name);
    if (name == "extract" || name == "substitute" || name == "can_substitute"
        || kind == ReflectionTrait::Range || kind == ReflectionTrait::TransformRange) {
        auto& td = meta_query_templates_[sym];
        if (!td) {
            td = arena().make<TemplateDef>();
            td->name = sym;
            td->ns = u32(meta_namespace_.value);
            td->params.push_back({nullptr, interner().intern(name == "extract" ? "T" : "R"), true});
        }
        return reflect_entity({MetaKind::Template, void_type, 0, td}, loc);
    }
    Type* result = nullptr;
    Vec<Type*> params{meta_info_};
    if (name == "type_of" || name == "parent_of" || name == "constant_of" || name == "object_of"
        || name == "dealias" || name == "template_of" || name == "return_type_of" || name == "variable_of") result = meta_info_;
    else if (name == "identifier_of" || name == "u8identifier_of" || name == "display_string_of"
             || name == "u8display_string_of") result = meta_text_type(name.starts_with("u8"), loc);
    else if (name == "source_location_of") {
        u32 source = interner().intern("source_location");
        need_decl(source);
        result = typedef_named(source);
        if (!result || !result->is_struct()) fatal(loc, "std::source_location requires <meta>");
        complete_grown(result);
    }
    else if (name == "size_of" || name == "bit_size_of" || name == "alignment_of") result = ulong_type;
    else if (name == "data_member_spec") {
        params.push_back(meta_options_type_);
        result = meta_info_;
    } else if (name == "offset_of") result = reflection_offset_type();
    else if (name == "operator_of") result = meta_operator_type();
    else if (name == "symbol_of" || name == "u8symbol_of") {
        params[0] = meta_operator_type();
        result = meta_text_type(name.starts_with("u8"), loc);
    }
    else if (name == "members_of" || name == "bases_of" || name == "subobjects_of"
             || name == "static_data_members_of" || name == "nonstatic_data_members_of") {
        params.push_back(meta_access_);
        result = Types::vector(meta_info_);
    } else if (name == "annotations_of_with_type") {
        params.push_back(meta_info_);
        result = Types::vector(meta_info_);
    } else if (name == "parameters_of" || name == "enumerators_of" || name == "template_arguments_of"
               || name == "annotations_of")
        result = Types::vector(meta_info_);
    else if (kind == ReflectionTrait::Unary) result = bool_type;
    else if (kind == ReflectionTrait::Transform) result = meta_info_;
    else if (kind == ReflectionTrait::Binary) {
        params.push_back(meta_info_);
        result = name == "type_order" ? ordering_type(0) : bool_type;
    } else if (kind == ReflectionTrait::Size) {
        if (name == "extent") params.push_back(uint_type);
        result = ulong_type;
    } else if (kind == ReflectionTrait::Element) {
        params.insert(params.begin(), ulong_type);
        result = meta_info_;
    } else if (name == "is_accessible" || name.starts_with("has_inaccessible_")) {
        if (!meta_builtin(name)) return nullptr;
        params.push_back(meta_access_);
        result = bool_type;
    } else if ((name.starts_with("is_") || name.starts_with("has_")) && meta_builtin(name))
        result = bool_type;
    else return nullptr;
    Func* f = arena().make<Func>();
    f->ty = func(result, params, false);
    f->name = sym;
    f->ns = u32(meta_namespace_.value);
    f->constexpr_kind = 3;
    for (Type* param : params) f->params.push_back(new_var(0, param));
    // Passing a query to a ranges adaptor must invoke the same evaluator
    // operation as a direct call, including exception propagation. Use the
    // ordinary hidden result slot for aggregate returns.
    Expr* query = mk(ExprKind::Reflection, result->is_vector() ? meta_range_ : result, loc);
    query->ival = sym;
    query->a = var_ref(f->params.front(), loc);
    if (params.size() == 2) query->b = var_ref(f->params.back(), loc);
    if (kind == ReflectionTrait::Element) swap(query->a, query->b);
    if (result->is_vector()) {
        Expr* vector = mk(ExprKind::Reflection, result, loc);
        vector->ival = interner().intern("#vector");
        vector->a = query;
        query = vector;
    }
    if (result->is_aggregate()) {
        add_sret_param(f->ty, f->params);
        f->hidden = 1;
        Expr* slot = un(ExprKind::Deref, result, var_ref(f->params.front(), loc));
        query = bin(ExprKind::Assign, result, slot, query);
    }
    f->body = mk_stmt(StmtKind::Return, loc);
    f->body->expr = query;
    f->locals = f->params;
    meta_query_functions_[sym] = f;
    return reflect_entity(reflected_function(f), loc);
}
