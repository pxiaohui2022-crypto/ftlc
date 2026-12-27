// MIT License, see LICENSE
// Included by sema_reflection.cpp inside the parser namespace.

Type* Parser::promotion_element(Type* src) {
    src = Types::unqual(src);
    if (src->kind == TypeKind::Array) return Types::unqual_elems(src->base);
    if (src == meta_range_) return meta_info_;
    if (src->is_string()) return char_type;
    if (src->is_vector()) return src->base;
    if (!src->is_struct() || !src->sd) return nullptr;
    const auto& sd = *src->sd;
    if (sd.std_array && sd.bindings.size() == 2) return Types::unqual_elems(sd.bindings[0].second.ty);
    if ((sd.std_span || sd.str_view || is_init_list(src) || (sd.tmpl && sd.tmpl->runtime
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

Expr* Parser::reflection_promotion_call(StringView name, bool outer, SrcLoc loc, Expr* arg, usize mark) {
    bool object = outer && name == "define_static_object";
    bool string = outer && name == "define_static_string";
    bool array = outer && name == "define_static_array";
    if (!array && !object && !string && name != "reflect_constant_array" && name != "reflect_constant_string")
        return nullptr;
    if (!arg) {
        expect(Tok::LParen);
        mark = temps_.size();
        arg = assignment();
        expect(Tok::RParen);
    }
    if (array) return reflection_static_array(arg, loc, mark);
    return promote_value(arg, object, string, string || name == "reflect_constant_string", loc, nullptr, mark);
}

Expr* Parser::checked_template_copy(Var* original, Expr* init, SrcLoc loc) {
    // [temp.arg.nontype] requires initializing the template parameter
    // object from the const candidate without changing its value.
    Type* t = original->ty;
    Expr* source = var_ref(original, loc);
    source->ty = Types::qual(t, Type::cv_const);
    Var* check = new_temp(t, loc);
    Expr* copy = init_object(check, source, loc);
    if (!copy) fatal(loc, "cannot copy a template parameter object");
    temp_dtor(check);
    Expr* e = defer_reflection("#checked_copy", comma(init, var_ref(original, loc)), loc);
    e->ty = t;
    e->b = comma(copy, var_ref(check, loc));
    return e;
}

Expr* Parser::promotion_loop(Expr* pre, Expr* first, Expr* last, Type*& element, bool text, SrcLoc loc) {
    Type* it = Types::unqual(first->ty);
    Type* sentinel = Types::unqual(last->ty);
    if (!element) {
        auto requires_concept = [&](StringView name, Vec<TArg> args) {
            u32 sym = interner().intern(name);
            need_decl(sym);
            auto* cd = concept_named(sym, 0);
            while (cd && !cd->td->runtime) cd = cd->other;
            return cd && eval_concept(cd, std::move(args));
        };
        if (!requires_concept("input_iterator", {TArg{it}})
            || !requires_concept("sentinel_for", {TArg{sentinel}, TArg{it}}))
            fatal(loc, "expected an input iterator and a compatible sentinel");
        need_decl(interner().intern("iter_value_t"));
        TemplateDef* td = named_template("iter_value_t");
        if (!td) fatal(loc, "std::iter_value_t is unavailable");
        element = Types::unqual_elems(instantiate_class(td, {TArg{it}}));
    }
    // Materialize each bound once and consume the range in a single pass.
    // A distinct sentinel need not be subtractable or dereferenceable.
    Stmt* block = mk_stmt(StmtKind::Block, loc);
    auto& stmts = block->list();
    if (pre) stmts.push_back(expr_stmt(pre, loc));
    auto bound = [&](Type* type, Expr* value) {
        Var* v = new_var(0, type);
        Stmt* decl = decl_stmt(v, loc);
        decl->expr = type->is_class() ? init_object(v, value, loc) : assign(var_ref(v, loc), value);
        stmts.push_back(decl);
        return var_ref(v, loc);
    };
    Expr* cur = bound(it, first);
    Expr* end = bound(sentinel, last);
    Stmt* loop = mk_stmt(StmtKind::For, loc);
    loop->expr = condition(binary(ExprKind::Ne, cur, end, loc));
    loop->step = incdec(cur, true, false, loc);
    usize mark = temps_.size();
    Expr* item = deref(cur, loc);
    if (obj_vol(item) || (Types::obj_cv(item->ty) & Type::cv_volatile))
        fatal(loc, "cannot read a volatile element during static promotion");
    if (element->kind == TypeKind::Array) {
        if (!same_type(element, Types::unqual_elems(item->ty))) fatal(loc, "invalid array range element");
        if (element->elem()->is_class() && !trait_value("is_trivially_copy_constructible", {element->elem()})) {
            // Recursive array promotion must still dereference *cur only once.
            Expr* save;
            Expr* row = str_bind(item, &save);
            Expr* data = decay(row);
            Expr* limit = binary(ExprKind::Add, data, int_lit(element->count, long_type, loc), loc);
            Type* sub = Types::unqual_elems(element->base);
            Expr* part = promotion_loop(save, data, limit, sub, false, loc);
            Expr* address = defer_reflection("extract", part, loc);
            address->ty = ref(Types::qual(element, Type::cv_const));
            item = un(ExprKind::Deref, Types::pointee(address->ty), address);
        }
    } else if (element->is_class()) {
        Vec<Expr*> args{item};
        item = finish_class_cast(element, args, nullptr, false, loc);
        if (!trait_value("is_trivially_copy_constructible", {element})) {
            Var* candidate = new_temp(element, loc);
            Expr* init = init_object(candidate, item, loc);
            temp_dtor(candidate);
            item = checked_template_copy(candidate, init, loc);
        }
    } else item = cast(item, element);
    Expr* append = defer_reflection("#append_element", item, loc);
    loop->body = expr_stmt(comma(append, flush_temps(mark)), loc);
    stmts.push_back(loop);
    for (Expr* obj : {end, cur})
        if (full_dtor(obj->ty)) stmts.push_back(expr_stmt(destroy(obj, false), loc));
    Expr* expr = mk(ExprKind::StmtExpr, void_type, loc);
    expr->stmt = block;
    Expr* info = defer_reflection(text ? "#input_string" : "#input_array", expr, loc);
    info->b = reflect_entity({MetaKind::Type, element}, loc);
    return info;
}

Expr* Parser::promote_value(Expr* arg, bool object, bool string, bool text, SrcLoc loc, Type** element, usize temp_mark) {
    if (obj_vol(arg) || (Types::obj_cv(arg->ty) & Type::cv_volatile))
        fatal(loc, "cannot read a volatile object during static promotion");
    Type* src = Types::unqual(unref(arg->ty));
    bool scalar = object && src->kind != TypeKind::Array && !src->is_class();
    Type* elem = scalar ? src : promotion_element(src);
    Expr* info = nullptr;
    if (object && src->is_class()) {
        info = reflect_constant_expr(arg, loc);
    } else {
        Expr* count = nullptr;
        auto need_copy = [&](Type* t) {
            return t && t->elem()->is_class() && !trait_value("is_trivially_copy_constructible", {t->elem()});
        };
        if (need_copy(elem) && src->kind == TypeKind::Array) {
            Expr* pre;
            Expr* range = str_bind(materialize(arg), &pre);
            Expr* data = decay(range);
            Expr* end = binary(ExprKind::Add, data, int_lit(src->count, long_type, loc), loc);
            info = promotion_loop(pre, data, end, elem, text, loc);
        } else if ((!elem || need_copy(elem)) && src->is_class() && !src->is_vector()) {
            // Preserve evaluation order and the range's lifetime. For raw
            // pointer iterators the interpreter can copy the contiguous image.
            Expr* pre;
            Expr* range = str_bind(materialize(arg), &pre);
            auto bound = [&](StringView name) {
                u32 sym = interner().intern(name);
                Vec<Expr*> args;
                if (class_member_named(src, sym)) return method_call(range, sym, args, loc);
                Vec<Func*> candidates;
                args.push_back(range);
                adl_cands(sym, args, nullptr, nullptr, candidates);
                if (candidates.empty()) fatal(loc, "expected a range with begin and end");
                return call_func(pick_overload(candidates, args, loc, "function", sym), args, loc);
            };
            Expr* first = bound("begin");
            Expr* last = bound("end");
            Type* it = Types::unqual(first->ty);
            if (points_to_vol(first)) fatal(loc, "cannot read a volatile element during static promotion");
            if (it->is_ptr() && !it->mem_of && !it->nullp && same_type_exact(it, Types::unqual(last->ty))
                && it->base->kind != TypeKind::Func && it->base->size && !(it->pcv & Type::cv_volatile)) {
                elem = Types::unqual_elems(it->base);
                if (need_copy(elem)) info = promotion_loop(pre, first, last, elem, text, loc);
                else {
                    Var* stored = new_temp(it, loc);
                    Expr* save = assign(var_ref(stored, loc), first);
                    arg = comma(comma(pre, save), var_ref(stored, loc));
                    count = binary(ExprKind::Sub, last, var_ref(stored, loc), loc);
                }
            } else info = promotion_loop(pre, first, last, elem, text, loc);
        }
        if (!elem) fatal(loc, "expected a supported constant range");
        if (element) *element = elem;
        Type* base = elem->elem();
        if (text && (elem->is_enum || !(elem->kind == TypeKind::Char || elem->kind == TypeKind::UChar || elem->chr)))
            fatal(loc, "static strings require a character range");
        Expr* ty = reflect_entity({MetaKind::Type, base}, loc);
        if (!evaluate_reflection_type("is_structural_type", ty->ival, 0, loc)->ival)
            fatal(loc, "static array elements must be structural types");
        if (base->is_class()) {
            if (reflection_has_anonymous_union(base)) fatal(loc, "cannot determine the active union member for reflection");
            auto* cd = concept_named(interner().intern("copy_constructible"), 0);
            while (cd && !cd->td->runtime) cd = cd->other;
            if (!cd || !eval_concept(cd, {TArg{base}}))
                fatal(loc, "static array elements must satisfy copy_constructible");
        }
        if (!scalar && (src->is_vector() || src->is_string())) {
            // Evaluate a temporary range once, using the same data and size
            // expressions as a range-for loop.
            Expr* pre;
            Expr* range = str_bind(materialize(arg), &pre);
            count = src->is_string() ? str_size(range) : vec_size(range);
            arg = src->is_string() ? str_data(range) : vec_data(range);
            if (need_copy(elem)) {
                Expr* end = binary(ExprKind::Add, arg, count, loc);
                info = promotion_loop(pre, arg, end, elem, text, loc);
            } else if (pre) arg = comma(pre, arg);
        }
        if (!info) {
            info = defer_reflection(scalar ? "#scalar" : text ? "#string" : "#array", arg, loc);
            info->b = count;
        }
        i64 id;
        if (constant_int(info, &id)) info = int_lit(id, meta_info_, loc);
        else if (!fn_ || fn_->constexpr_kind != 3) {
            if (ce_hard_) explain_const_failure();
            fatal(loc, "range is not a constant expression");
        }
    }
    // A folded invocation owns its input temporaries. Their cleanup must
    // not escape into a global initializer or an unrelated runtime worker.
    // Deferred invocations still need the normal full-expression cleanup.
    if (info->kind == ExprKind::Int && temps_.size() > temp_mark) temps_.resize(temp_mark);
    if (string || scalar)
        return reflection_query("extract", info, nullptr, ptr(Types::qual(elem, Type::cv_const)), loc);
    if (object) {
        Type* target = ref(Types::qual(src, Type::cv_const));
        return addr_of(reflection_query("extract", info, nullptr, target, loc));
    }
    return info;
}

Expr* Parser::reflection_static_array(Expr* arg, SrcLoc loc, usize temp_mark) {
    Type* src = Types::unqual(unref(arg->ty));
    Type* base = nullptr;
    Expr* info = promote_value(arg, false, false, false, loc, &base, temp_mark);
    Type* elem = Types::qual(base, Type::cv_const);
    Type* ptr_type = ptr(elem);
    i64 extent = -1;
    if (src->kind == TypeKind::Array) extent = src->count;
    else if (src->is_struct() && src->sd && (src->sd->std_array || src->sd->std_span)
             && src->sd->bindings.size() == 2) extent = src->sd->bindings[1].second.value;
    else if (src->is_struct() && src->sd && !src->is_owning()) {
        // Probe the size of an unknown reference. A constexpr source object
        // alone does not make a range statically sized.
        u32 size = interner().intern("size");
        i64 n;
        if (class_member_named(src, size) && softly([&] {
                Var* unknown = new_var(0, ref(arg->ty));
                Vec<Expr*> args;
                Expr* value = method_call(var_ref(unknown, loc), size, args, loc);
                return value->ty->is_integer() && !value->ty->is_enum && constant_int(value, &n) && n >= 0;
            })) extent = n;
    }
    need_decl(interner().intern("span"));
    TemplateDef* td = named_template("span");
    if (!td) fatal(loc, "std::span is unavailable");
    TArg n{nullptr, extent};
    n.vty = ulong_type;
    Type* result = instantiate_class(td, {TArg{elem}, n});
    complete_lazy(result);
    Expr* before = nullptr;
    if (info->kind == ExprKind::Reflection) {
        // The two projections must see one materialization, including when
        // the input range is returned by a function with side effects.
        Var* saved = new_temp(meta_info_, loc);
        before = assign(var_ref(saved, loc), info);
        info = var_ref(saved, loc);
    }
    Expr* data = reflection_query("#span_data", info, nullptr, ptr_type, loc);
    Expr* count = reflection_query("#span_size", info, nullptr, ulong_type, loc);
    Vec<Expr*> args{data, count};
    Expr* span = finish_class_cast(result, args, nullptr, false, loc);
    return before ? comma(before, span) : span;
}
