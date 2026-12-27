// MIT License, see LICENSE
// Included by sema_reflection.cpp inside the parser namespace.

Type* Parser::promotion_element(Type* src) {
    src = Types::unqual(src);
    if (src->kind == TypeKind::Array) return Types::unqual_elems(src->base);
    if (src == meta_range_) return meta_info_;
    if (src->is_string()) return char_type;
    if (src->is_vector()) return src->base->kind == TypeKind::Bool ? nullptr : src->base;
    if (!src->is_struct() || !src->sd) return nullptr;
    const auto& sd = *src->sd;
    if (sd.std_array && sd.bindings.size() == 2) return Types::unqual_elems(sd.bindings[0].second.ty);
    if ((sd.std_span || sd.str_view || (sd.tmpl && sd.tmpl->runtime
        && interner().name(sd.tmpl->name) == "__ftl_ustring_view"))
        && sd.fields.size() == 2 && sd.fields[0].ty->is_ptr())
        return Types::unqual_elems(sd.fields[0].ty->base);
    return nullptr;
}

Type* Parser::promotion_type(Type* element, i64 count) {
    if (!count) {
        TemplateDef* td = hook_template(HookId::lib_array);
        if (!td) return nullptr;
        TArg n{nullptr, 0};
        n.vty = ulong_type;
        return instantiate_class(td, {TArg{element}, n});
    }
    // NTTP interning keys include the canonical type. Reuse the same array
    // type for equal extents and element types, regardless of the source range.
    for (Type* t : meta_array_types_)
        if (t->count == count && same_type_cv(t->base, element)) return t;
    Type* t = array(element, count);
    meta_array_types_.push_back(t);
    return t;
}

Expr* Parser::reflection_promotion_call(StringView name, SrcLoc loc) {
    StringView outer = peek(2).kind == Tok::Ident ? interner().name(peek(2).sym) : StringView{};
    bool object = outer == "define_static_object";
    bool string = outer == "define_static_string";
    if (!object && !string && name != "reflect_constant_array" && name != "reflect_constant_string") return nullptr;
    if (!contains(lx_.includes, "meta")) fatal(loc, "reflection queries require <meta>");
    ++reflection_queries_;
    init_reflection();
    pos_ += object || string ? 3 : 5;
    expect(Tok::LParen);
    Expr* arg = assignment();
    expect(Tok::RParen);
    Type* src = Types::unqual(unref(arg->ty));
    bool scalar = object && src->kind != TypeKind::Array && !src->is_class();
    bool text = string || name == "reflect_constant_string";
    Type* elem = scalar ? src : promotion_element(src);
    Expr* info;
    if (object && src->is_class()) {
        info = reflect_constant_expr(arg, loc);
    } else {
        if (!elem) fatal(loc, "expected a supported constant range");
        Type* base = elem->elem();
        if (text && (elem->is_enum || !(elem->kind == TypeKind::Char || elem->kind == TypeKind::UChar || elem->chr)))
            fatal(loc, "static strings require a character range");
        Expr* ty = reflect_entity({MetaKind::Type, base}, loc);
        if (!evaluate_reflection_type("is_structural_type", ty->ival, 0, loc)->ival
            || (base->is_class() && !trait_value("is_trivially_copy_constructible", {base})))
            fatal(loc, "static array elements must be trivially copyable structural types");
        Expr* count = nullptr;
        if (!scalar && (src->is_vector() || src->is_string())) {
            // Evaluate a temporary range once, using the same data and size
            // expressions as a range-for loop.
            Expr* pre;
            Expr* range = str_bind(materialize(arg), &pre);
            count = src->is_string() ? str_size(range) : vec_size(range);
            arg = src->is_string() ? str_data(range) : vec_data(range);
            if (pre) arg = comma(pre, arg);
        }
        info = defer_reflection(scalar ? "#scalar" : text ? "#string" : "#array", arg, loc);
        info->b = count;
        i64 id;
        if (constant_int(info, &id)) info = int_lit(id, meta_info_, loc);
        else if (!fn_ || fn_->constexpr_kind != 3) fatal(loc, "range is not a constant expression");
    }
    if (string || scalar)
        return reflection_query("extract", info, nullptr, ptr(Types::qual(elem, Type::cv_const)), loc);
    if (object) {
        Type* target = ref(Types::qual(src, Type::cv_const));
        return addr_of(reflection_query("extract", info, nullptr, target, loc));
    }
    return info;
}
