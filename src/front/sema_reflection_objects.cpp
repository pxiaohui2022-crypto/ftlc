// MIT License, see LICENSE
// Included by sema_reflection.cpp within the parser namespace.

Expr* Parser::reflect_object_var(Var* v, SrcLoc loc) {
    if (!v || !v->global || v->tls || v->is_temp || meta_literal_objects_.contains(v))
        fatal(loc, "reflection requires an object with static storage duration");
    Type* t = v->ty;
    if (t->kind == TypeKind::Ref) return reflect_object_expr(var_ref(v, loc), loc);
    if (v->is_const || v->cv & Var::obj_const) t = Types::qual(t, Type::cv_const);
    if (v->cv & Var::obj_vol) t = Types::qual(t, Type::cv_volatile);
    MetaEntity m{MetaKind::Object, t};
    m.variable = v;
    return reflect_entity(m, loc);
}

Expr* Parser::reflect_object_expr(Expr* e, SrcLoc loc) {
    if (e->kind == ExprKind::Var || (e->kind == ExprKind::Int && e->var)) return reflect_object_var(e->var, loc);
    if (e->is_lvalue() && e->ty->kind != TypeKind::Func && !e->bit_width) {
        ConstVal value = const_value(e, ConstVal::Address);
        if (value.kind == ConstVal::Sym && value.var && !value.i && value.var->ty->kind != TypeKind::Ref
            && same_type(value.var->ty, e->ty)) return reflect_object_var(value.var, loc);
        if (fn_ && fn_->constexpr_kind == 3)
            return defer_reflection("#object", addr_of(e), loc);
    }
    fatal(loc, "'reflect_object' requires a static object lvalue");
}

Expr* Parser::reflection_object_query(StringView name, MetaEntity m, Type* result, SrcLoc loc) {
    bool object = m.kind == MetaKind::Object;
    bool var = m.kind == MetaKind::Variable;
    if (name == "is_object") return int_lit(object, bool_type, loc);
    if (object) {
        if (name == "type_of") return reflect_entity({MetaKind::Type, m.owner}, loc);
        if (name == "has_identifier" || name == "has_parent") return int_lit(0, bool_type, loc);
        if (name == "identifier_of" || name == "parent_of") fatal(loc, "an object has no name or parent");
    }
    if (name == "object_of") {
        if (object) return reflect_entity(m, loc);
        if (!var) fatal(loc, "'object_of' requires an object or variable");
        return reflect_object_var(m.variable, loc);
    }
    if (name == "constant_of") {
        if (m.kind == MetaKind::Value || m.kind == MetaKind::Function) return reflect_entity(m, loc);
        if ((var || object) && meta_promoted_arrays_.contains(m.variable)) {
            MetaEntity promoted{MetaKind::Variable, void_type};
            promoted.variable = m.variable;
            return reflect_entity(promoted, loc);
        }
        if (m.kind == MetaKind::Enumerator)
            return reflect_constant_expr(int_lit((*enum_scope(m.owner))[m.index].second, m.owner, loc), loc);
        if (!object && !var) fatal(loc, "'constant_of' requires a constant or typed entity");
        if (m.variable->ty->kind == TypeKind::Ref) m = reflected(reflect_object_var(m.variable, loc));
        if (!m.variable->const_init && !m.variable->const_agg && !m.variable->is_const)
            fatal(loc, "object is not usable in a constant expression");
        return reflect_constant_expr(var_value(m.variable, loc), loc);
    }
    if (name == "extract" && m.kind != MetaKind::Enumerator) return reflection_extract(m, result, loc);
    return nullptr;
}

Expr* Parser::reflection_extract(MetaEntity m, Type* result, SrcLoc loc) {
    Type* target = Types::unqual(result);
    auto convert_pointer = [&](Expr* e) {
        Type* source = Types::unqual(e->ty);
        if (same_type_exact(source, target)) return e;
        if (source->mem_of && target->mem_of && same_type(source->mem_of, target->mem_of)
            && source->base->kind == TypeKind::Func && same_or_drops_nx(source, target))
            return int_lit(e->ival, target, loc);
        if (source->mem_of && target->mem_of && same_type(source->mem_of, target->mem_of)
            && same_type(source->base, target->base)
            && !(source->base->cv & ~target->base->cv) && source->base->kind != TypeKind::Func)
            return int_lit(e->ival, target, loc);
        if (source->is_ptr() && target->is_ptr() && !source->mem_of && !target->mem_of
            && (similar_ptr(source, target) || (source->base->kind == TypeKind::Func && target->base->kind == TypeKind::Func))
            && trait_value("is_convertible", {source, target})) return cast(e, target);
        fatal(loc, "incompatible pointer type in 'extract'");
    };
    if (m.kind == MetaKind::Function) {
        Func* f = m.function;
        if (f->is_ctor || f->method == S_dtor || entity_deleted(f) || f->constexpr_kind == 3)
            fatal(loc, "cannot take the address of this function");
        deduce_ret_now(f);
        use(f);
        return convert_pointer(f->cls && !f->is_static && !f->xobj ? member_fn_pointer(f, f->cls, loc)
                                                                    : func_address(f, loc));
    }
    if (m.kind == MetaKind::Member) {
        const Field& field = m.owner->sd->fields[m.index];
        if (field.bit_width || field.ty->kind == TypeKind::Ref)
            fatal(loc, "a bit-field or reference member has no member pointer");
        u8 cv = u8((field.is_const ? Type::cv_const : 0) | (field.is_volatile ? Type::cv_volatile : 0));
        Type* member = member_ptr_type(m.owner, Types::qual(field.ty, cv));
        return convert_pointer(int_lit(field.offset + 1, member, loc));
    }
    if (m.kind == MetaKind::Variable) {
        Var* v = m.variable;
        if (!v->const_init && !v->const_agg && !v->is_const && v->ty->kind != TypeKind::Ref)
            fatal(loc, "variable is not usable in a constant expression");
        if (target->kind == TypeKind::Ref || v->ty->kind == TypeKind::Array)
            m = reflected(reflect_object_var(v, loc));
        else m = reflected(reflect_constant_expr(var_value(v, loc), loc));
    }
    if (m.kind == MetaKind::Object && target->kind == TypeKind::Ref) {
        Type* u = Types::pointee(target);
        if (!same_type(u, m.owner) || (m.owner->cv & ~u->cv))
            fatal(loc, "reference extraction requires a qualification-compatible object type");
        Expr* e = reflection_value(m, loc);
        e->ty = u;
        e->xvalue = target->rref;
        return e;
    }
    if (m.kind != MetaKind::Value && m.kind != MetaKind::Object)
        fatal(loc, "cannot extract a value from this reflection");
    if (m.kind == MetaKind::Object && !m.variable->const_init && !m.variable->const_agg && !m.variable->is_const)
        fatal(loc, "object is not usable in a constant expression");
    Expr* value = reflection_value(m, loc);
    if (m.owner->kind == TypeKind::Array && target->is_ptr()) return convert_pointer(decay(value));
    if ((m.owner->is_ptr() && !m.owner->nullp) || m.owner->mem_of) return convert_pointer(value);
    if (!same_type_exact(target, Types::unqual(m.owner))) fatal(loc, "extraction requires the declared type");
    if (m.kind == MetaKind::Value) return value;
    if (target->is_class()) {
        Vec<Expr*> args{value};
        return finish_class_cast(target, args, nullptr, false, loc);
    }
    return var_value(m.variable, loc);
}
