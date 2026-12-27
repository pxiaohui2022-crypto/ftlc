// MIT License, see LICENSE
// Included by sema_reflection.cpp within the parser namespace.

namespace {
enum class ReflectionTrait { None, Unary, Binary, Range, Transform, TransformRange, Size, Element };

ReflectionTrait reflection_trait(StringView name) {
    using K = ReflectionTrait;
    static constexpr StringView transforms[] = {
        "remove_const", "remove_volatile", "remove_cv", "add_const", "add_volatile", "add_cv",
        "remove_reference", "add_lvalue_reference", "add_rvalue_reference", "make_signed", "make_unsigned",
        "remove_extent", "remove_all_extents", "remove_pointer", "add_pointer", "remove_cvref", "decay",
        "underlying_type", "unwrap_reference", "unwrap_ref_decay"
    };
    static constexpr StringView binary[] = {
        "is_same", "is_base_of", "is_virtual_base_of", "is_convertible", "is_nothrow_convertible",
        "is_layout_compatible", "is_pointer_interconvertible_base_of", "is_assignable", "is_trivially_assignable",
        "is_nothrow_assignable", "is_swappable_with", "is_nothrow_swappable_with"
    };
    static constexpr StringView many[] = {
        "is_constructible", "is_trivially_constructible", "is_nothrow_constructible",
        "is_invocable", "is_invocable_r", "is_nothrow_invocable", "is_nothrow_invocable_r"
    };
    static constexpr StringView unary[] = {
        "is_void", "is_null_pointer", "is_integral", "is_floating_point", "is_array", "is_pointer",
        "is_lvalue_reference", "is_rvalue_reference", "is_member_object_pointer", "is_member_function_pointer",
        "is_enum", "is_union", "is_class", "is_function", "is_reflection", "is_reference", "is_arithmetic",
        "is_fundamental", "is_object", "is_scalar", "is_compound", "is_member_pointer", "is_const", "is_volatile",
        "is_trivially_copyable", "is_standard_layout", "is_empty", "is_polymorphic", "is_abstract", "is_final",
        "is_aggregate", "is_structural", "is_signed", "is_unsigned", "is_bounded_array", "is_unbounded_array",
        "is_scoped_enum", "is_default_constructible", "is_copy_constructible", "is_move_constructible",
        "is_copy_assignable", "is_move_assignable", "is_swappable", "is_destructible", "is_implicit_lifetime",
        "is_trivially_default_constructible", "is_trivially_copy_constructible", "is_trivially_move_constructible",
        "is_trivially_copy_assignable", "is_trivially_move_assignable", "is_trivially_destructible",
        "is_nothrow_default_constructible", "is_nothrow_copy_constructible", "is_nothrow_move_constructible",
        "is_nothrow_copy_assignable", "is_nothrow_move_assignable", "is_nothrow_swappable", "is_nothrow_destructible"
    };
    if (name == "rank" || name == "extent" || name == "tuple_size" || name == "variant_size") return K::Size;
    if (name == "tuple_element" || name == "variant_alternative") return K::Element;
    if (name == "common_type" || name == "common_reference" || name == "invoke_result") return K::TransformRange;
    if (name == "has_unique_object_representations" || name == "has_virtual_destructor") return K::Unary;
    if (name == "reference_constructs_from_temporary" || name == "reference_converts_from_temporary"
        || name == "type_order") return K::Binary;
    if (contains(transforms, name)) return K::Transform;
    if (!name.ends_with("_type")) return K::None;
    name.remove_suffix(5);
    return contains(unary, name) ? K::Unary : contains(binary, name) ? K::Binary
         : contains(many, name) ? K::Range : K::None;
}
}

Expr* Parser::reflection_info_range(SrcLoc loc) {
    Expr* input = is(Tok::LBrace) ? initializer() : assignment();
    if (Types::unqual(input->ty) == meta_range_) return input;
    bool immediate = fn_ && fn_->constexpr_kind == 3 && !ice_;
    if (input->kind != ExprKind::InitList) {
        meta_check_sequence(input);
        Expr* seq = mk(ExprKind::Reflection, meta_range_, loc);
        seq->a = input;
        seq->ival = interner().intern("#sequence");
        i64 id;
        if (!immediate && constant_int(seq, &id)) return int_lit(id, meta_range_, loc);
        if (!fn_ || fn_->constexpr_kind != 3) fatal(loc, "expected a constant reflection sequence");
        return seq;
    }
    meta_ranges_.emplace_back();
    Expr* range = int_lit(i64(meta_ranges_.size()), meta_range_, loc);
    for (Expr* item : input->args()) {
        if (Types::unqual(item->ty) != meta_info_) fatal(item->loc, "expected std::meta::info in reflection range");
        i64 value;
        if (range->kind == ExprKind::Int && (!immediate || item->kind == ExprKind::Int) && constant_int(item, &value))
            meta_ranges_[range->ival - 1].push_back(int_lit(value, meta_info_, item->loc));
        else range = reflection_query("#append", range, item, meta_range_, loc);
    }
    return range;
}

Expr* Parser::reflection_type_call(StringView name, SrcLoc loc) {
    using K = ReflectionTrait;
    K kind = reflection_trait(name);
    if (kind == K::None) return nullptr;
    expect(Tok::LParen);
    auto info = [&]() {
        Expr* e = assignment();
        if (Types::unqual(e->ty) != meta_info_) fatal(e->loc, "expected std::meta::info");
        return e;
    };
    auto index = [&]() {
        Expr* e = assignment();
        if (!e->ty->is_integer() || scoped_enum(e->ty)) fatal(e->loc, "expected an integer index");
        return cast(e, name == "extent" ? uint_type : ulong_type);
    };
    Expr *arg = nullptr, *aux = nullptr;
    if (kind == K::Element) {
        aux = index();
        expect(Tok::Comma);
        arg = info();
    } else if (kind == K::Range || kind == K::TransformRange) {
        if (name != "common_type" && name != "common_reference") {
            arg = info();
            expect(Tok::Comma);
        }
        if (name.ends_with("_r_type")) {
            meta_ranges_.emplace_back();
            Expr* prefix = int_lit(i64(meta_ranges_.size()), meta_range_, loc);
            prefix = reflection_query("#append", prefix, arg, meta_range_, loc);
            prefix = reflection_query("#append", prefix, info(), meta_range_, loc);
            expect(Tok::Comma);
            arg = reflection_query("#concat", prefix, reflection_info_range(loc), meta_range_, loc);
        } else if (arg) aux = reflection_info_range(loc);
        else arg = reflection_info_range(loc);
    } else {
        arg = info();
        if (kind == K::Binary) {
            expect(Tok::Comma);
            aux = info();
        } else if (name == "extent" && accept(Tok::Comma)) aux = index();
    }
    expect(Tok::RParen);
    Type* result = name == "type_order" ? ordering_type(0) : kind == K::Size ? ulong_type
        : kind == K::Transform || kind == K::TransformRange || kind == K::Element ? meta_info_ : bool_type;
    return reflection_query(name, arg, aux, result, loc);
}

Expr* Parser::evaluate_reflection_type(StringView name, i64 arg, i64 aux, SrcLoc loc) {
    using K = ReflectionTrait;
    auto elements = [&](i64 id) -> const Vec<Expr*>& {
        if (id <= 0 || u64(id) > meta_ranges_.size()) fatal(loc, "expected a reflection range");
        return meta_ranges_[usize(id - 1)];
    };
    if (name == "#append" || name == "#concat") {
        Vec<Expr*> values = elements(arg);
        if (name == "#append") values.push_back(int_lit(aux, meta_info_, loc));
        else {
            const auto& more = elements(aux);
            values.insert(values.end(), more.begin(), more.end());
        }
        meta_ranges_.push_back(std::move(values));
        return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
    }
    K kind = reflection_trait(name);
    if (kind == K::None) return nullptr;
    Vec<Type*> ts;
    auto add = [&](i64 id) {
        if (id <= 0 || u64(id) > meta_entities_.size() || meta_entities_[id-1].kind != MetaKind::Type) return false;
        ts.push_back(meta_entities_[id-1].owner);
        return true;
    };
    if (kind == K::Range || kind == K::TransformRange) {
        if (aux && !add(arg)) return meta_failure(loc, "'{}' requires a reflection of a type", name);
        for (Expr* e : elements(aux ? aux : arg))
            if (!add(e->ival)) return meta_failure(loc, "'{}' requires a reflection of a type", name);
    } else if (!add(arg) || (kind == K::Binary && !add(aux)))
        return meta_failure(loc, "'{}' requires a reflection of a type", name);
    if (ts.empty()) return meta_failure(loc, "'{}' requires at least one type", name);
    Type* t = ts[0];
    if (name == "type_order") return type_order(t, ts[1], loc);
    if (name == "rank" || name == "extent") {
        i64 n = 0;
        for (; t->kind == TypeKind::Array; t = t->base, ++n)
            if (name == "extent" && n == aux)
                return int_lit(t->count > 0 ? t->count : 0, ulong_type, loc);
        return int_lit(name == "rank" ? n : 0, ulong_type, loc);
    }
    if (name == "tuple_size" || (name == "tuple_element" && lib_tuple_like(t))) {
        TemplateDef* td = named_template("tuple_size");
        Type* inst = td && (lib_tuple_like(t) || tuple_like(t)) ? instantiate_class(td, {TArg{t}}) : nullptr;
        Expr* size = inst ? static_member(inst, S_value, loc) : nullptr;
        if (!size) return meta_failure(loc, "incomplete type 'std::tuple_size<{}>'", Types::display(t));
        i64 count = const_int(size);
        if (name == "tuple_size") return int_lit(count, ulong_type, loc);
        if (aux < 0 || aux >= count) return meta_failure(loc, "tuple index out of bounds");
    }
    bool transform = kind == K::Transform || kind == K::TransformRange || kind == K::Element;
    StringView base = name;
    if (!transform && base.ends_with("_type")) base.remove_suffix(5);
    auto pred = [&](bool value) { return int_lit(value, bool_type, loc); };
    // [meta.unary.prop] and [meta.rel]. A non-type reflection is a
    // catchable domain error above. Violating the corresponding trait's
    // completeness preconditions is ill-formed even inside a try block.
    auto complete = [&](Type* u) {
        u = Types::unqual(u);
        while (u->kind == TypeKind::Array && u->count >= 0) u = Types::unqual(u->base);
        if (!u->is_class()) return;
        complete_grown(u);
        if (!u->sd || !u->sd->complete)
            fatal(loc, "type trait '{}' requires a complete type, got '{}'", name, Types::display(u));
    };
    auto nonunion = [](Type* u) { return u->is_struct() && u->sd && !u->sd->is_union; };
    if (base == "is_base_of" || base == "is_virtual_base_of" || base == "is_pointer_interconvertible_base_of") {
        if (!nonunion(t) || !nonunion(ts[1])) return pred(false);
        if (base != "is_virtual_base_of" && same_type(Types::unqual(t), Types::unqual(ts[1]))) return pred(true);
        complete(ts[1]);
    } else if (base == "is_trivially_copyable" || base == "is_standard_layout" || base == "is_structural"
               || base == "has_unique_object_representations") {
        complete(t->elem());
    } else if (base == "is_empty" || base == "is_polymorphic" || base == "is_abstract"
               || base == "has_virtual_destructor") {
        if (!nonunion(t)) return pred(false);
        complete(t);
    } else if (base == "is_final" || base == "is_aggregate" || base == "is_implicit_lifetime") {
        if (t->is_class()) complete(t);
    } else if ((kind == K::Binary && base != "is_same") || kind == K::Range || base == "invoke_result"
               || base.ends_with("_constructible") || base.ends_with("_assignable")
               || base.ends_with("_destructible") || base.ends_with("_swappable")) {
        for (Type* u : ts) complete(u);
    }
    if (base == "is_reflection") return pred(Types::unqual(t) == meta_info_);
    if (Types::unqual(t) == meta_info_) {
        if (base == "is_enum" || base == "is_scoped_enum" || base == "is_compound") return pred(false);
        if (base == "is_fundamental") return pred(true);
    }
    // The two consteval-only library classes use compact compiler handles.
    // Their representation is not a user-visible enumeration.
    if (Types::unqual(t) == meta_access_ || Types::unqual(t) == meta_options_type_) {
        if (base == "is_enum" || base == "is_scoped_enum" || base == "is_scalar") return pred(false);
        if (base == "is_class" || base == "is_compound") return pred(true);
        if (base == "underlying_type") return meta_failure(loc, "'underlying_type' requires an enum type");
    }
    if (base == "is_structural") {
        // [temp.param] admits scalars, lvalue references and literal classes.
        // An array may occur inside a structural class, but not at top level.
        if (t->kind == TypeKind::Ref) return pred(!t->rref);
        if (!t->is_class()) return pred(t->is_scalar());
        complete_lazy(t);
        Function<bool(Type*)> literal = [&](Type* type) {
            type = type->elem();
            if (!type->is_class()) return true;
            complete_lazy(type);
            StructDef* sd = type->sd;
            if (!sd || !sd->complete || (sd->dtor && sd->dtor->constexpr_kind < 2)) return false;
            if (has_user_ctor(type) && none_of(sd->methods, [](Func* f) {
                    return f->is_ctor && f->constexpr_kind != 1;
                })) return false;
            for (const auto& b : sd->bases) if (!literal(b.ty)) return false;
            for (const auto& f : sd->fields) if (f.is_volatile || !literal(f.ty)) return false;
            return true;
        };
        return pred(literal(t) && structural(t));
    }
    if (base == "is_virtual_base_of") {
        if (!t->is_class() || !ts[1]->is_class()) return pred(false);
        complete_lazy(ts[1]);
        return pred(any_of(ts[1]->sd->vbases, [&](const VBase& b) { return b.ty->sd == t->sd; }));
    }
    if ((base == "make_signed" || base == "make_unsigned")
        && (!t->is_integer() || t->mem_of || t->kind == TypeKind::Bool || Types::unqual(t) == meta_info_))
        return meta_failure(loc, "'{}' requires an integral type other than bool or an enum", name);
    if (base == "underlying_type" && (!t->is_enum || Types::unqual(t) == meta_info_))
        return meta_failure(loc, "'underlying_type' requires an enum type");
    if (!transform && (type_trait_name(base) || base == "is_nothrow_convertible")) {
        if (base != "is_same")
            for (Type* u : ts) complete_lazy(unref(u)->elem());
        return pred(trait_value(base, ts));
    }
    if (name == "invoke_result" && !evaluate_reflection_type("is_invocable_type", arg, aux, loc)->ival)
        return meta_failure(loc, "invalid invocation in 'invoke_result'");
    // Use the same library specializations and alias templates as <type_traits>.
    // In particular, user-provided tuple and common_type specializations apply.
    String symbol = String(base) + (transform ? "_t" : "_v");
    u32 sym = interner().intern(symbol);
    const Entry* entry = std_entry(sym);
    if (!entry && library_left_out(lx_.lib_load, sym) && demand_records(sym)) entry = std_entry(sym);
    if (!entry || entry->kind != EntryKind::Template) fatal(loc, "unavailable type trait '{}'", name);
    auto td = static_cast<TemplateDef*>(entry->p);
    Vec<TArg> args;
    if (kind == K::Element) args.push_back({nullptr, aux});
    for (Type* u : ts) args.push_back({u});
    if (transform) {
        Type* result = instantiate_class(td, template_args(td, std::move(args)));
        if (!result || is_dependent(result)) fatal(loc, "invalid type transformation '{}'", name);
        return reflect_entity({MetaKind::Type, result}, loc);
    }
    Expr* value = var_template_ref(td, loc, &args);
    return int_lit(const_int(value), kind == K::Size ? ulong_type : bool_type, loc);
}
