// MIT License, see LICENSE
// Included by sema_reflection.cpp within the parser namespace.

// [meta.reflection.operators] fixes the order and the first value (1).
// The single table supplies the enum scope, reverse lookup and both encodings.
static constexpr struct { const char* name; const char* symbol; } meta_ops[] = {
    {"op_new", "new"}, {"op_delete", "delete"}, {"op_array_new", "new[]"}, {"op_array_delete", "delete[]"},
    {"op_co_await", "co_await"}, {"op_parentheses", "()"}, {"op_square_brackets", "[]"}, {"op_arrow", "->"},
    {"op_arrow_star", "->*"}, {"op_tilde", "~"}, {"op_exclamation", "!"}, {"op_plus", "+"},
    {"op_minus", "-"}, {"op_star", "*"}, {"op_slash", "/"}, {"op_percent", "%"},
    {"op_caret", "^"}, {"op_ampersand", "&"}, {"op_equals", "="}, {"op_pipe", "|"},
    {"op_plus_equals", "+="}, {"op_minus_equals", "-="}, {"op_star_equals", "*="}, {"op_slash_equals", "/="},
    {"op_percent_equals", "%="}, {"op_caret_equals", "^="}, {"op_ampersand_equals", "&="}, {"op_pipe_equals", "|="},
    {"op_equals_equals", "=="}, {"op_exclamation_equals", "!="}, {"op_less", "<"}, {"op_greater", ">"},
    {"op_less_equals", "<="}, {"op_greater_equals", ">="}, {"op_spaceship", "<=>"},
    {"op_ampersand_ampersand", "&&"}, {"op_pipe_pipe", "||"}, {"op_less_less", "<<"},
    {"op_greater_greater", ">>"}, {"op_less_less_equals", "<<="}, {"op_greater_greater_equals", ">>="},
    {"op_plus_plus", "++"}, {"op_minus_minus", "--"}, {"op_comma", ","}
};

Type* Parser::meta_operator_type() {
    if (meta_operators_) return meta_operators_;
    // Unlike info, operators is a regular scoped enum, usable at run time.
    Type* t = arena().make<Type>(*int_type);
    t->ptr_cache = t->unq = t->quals = nullptr;
    t->is_enum = true;
    EnumDef& d = enums_[t];
    d.key = "std::meta::operators";
    d.defined = d.scoped = d.user_scoped = d.fixed = d.lib = true;
    for (const auto& op : meta_ops) d.scope.push_back({interner().intern(op.name), i64(d.scope.size() + 1)});
    return meta_operators_ = t;
}

Expr* Parser::meta_operator_value(StringView name, SrcLoc loc, bool reflect) {
    Type* t = meta_operator_type();
    if (reflect && name != "operators") fatal(loc, "'^^' cannot be applied to a using-declaration");
    if (name == "operators") {
        if (!reflect && (is(Tok::LParen) || is(Tok::LBrace))) {
            bool brace = next().kind == Tok::LBrace;
            Tok close = brace ? Tok::RBrace : Tok::RParen;
            if (accept(close)) return int_lit(0, t, loc);
            Expr* value = assignment();
            expect(close);
            if (brace && !value->ty->is_integer()) fatal(loc, "expected integer initializer for std::meta::operators");
            return explicit_cast(value, t);
        }
        expect(Tok::ColonColon);
        name = interner().name(expect(Tok::Ident).sym);
    }
    usize i = 0;
    for (const auto& op : meta_ops) {
        if (name == op.name)
            return reflect ? reflect_entity({MetaKind::Enumerator, t, i}, loc) : int_lit(i64(i + 1), t, loc);
        ++i;
    }
    fatal(loc, "no enumerator '{}' in std::meta::operators", name);
}

Expr* Parser::meta_operator_symbol(i64 value, bool utf8, SrcLoc loc) {
    if (value < 1 || u64(value) > std::size(meta_ops)) return meta_failure(loc, "invalid std::meta::operators value");
    Expr* text = str_literal(meta_ops[usize(value - 1)].symbol, loc);
    if (utf8) text->ty = Types::array(char8_type, text->ty->count);
    return text;
}

StringView Parser::meta_function_name(u32 sym) const {
    StringView id = last_name(interner().name(sym));
    // Coroutine parsing interns this two-token operator under an internal
    // name. Restore its source spelling for all public reflection queries.
    return id == "__ftl_op_co_await" ? StringView("operator co_await") : id;
}

Expr* Parser::meta_operator_of(MetaEntity m, SrcLoc loc) {
    u32 sym = 0;
    if (m.kind == MetaKind::Function) sym = m.function->cls ? m.function->method : m.function->name;
    if (m.kind == MetaKind::Template && !m.tmpl->is_class && !m.tmpl->is_var) sym = m.tmpl->name;
    StringView name = sym ? meta_function_name(sym) : StringView();
    if (name.starts_with("operator")) {
        name.remove_prefix(8);
        if (name.starts_with(" ")) name.remove_prefix(1);
        i64 value = 1;
        for (const auto& op : meta_ops) {
            if (name == op.symbol) return int_lit(value, meta_operator_type(), loc);
            ++value;
        }
    }
    return meta_failure(loc, "operator_of requires an operator function or operator function template");
}

Expr* Parser::reflect_free_operator(int ns, usize last, SrcLoc loc) {
    pos_ += last + 1;
    u32 sym = operator_name();
    const Entry* entry = lookup_q(ns, sym);
    if (entry && entry->kind == EntryKind::Func) {
        Func* f = static_cast<Func*>(entry->p);
        if (f->next_overload) fatal(loc, "cannot reflect an unresolved overload set");
        return reflect_entity(reflected_function(f), loc);
    }
    if (entry && entry->kind == EntryKind::Template) {
        TemplateDef* td = static_cast<TemplateDef*>(entry->p);
        if (td->next || td->plain) fatal(loc, "cannot reflect an unresolved overload set");
        if (is(Tok::Lt)) return reflect_nonclass_specialization(td, parse_template_arg_list(td), loc);
        return reflect_entity({MetaKind::Template, void_type, 0, td}, loc);
    }
    fatal(loc, "no matching operator declaration");
}
