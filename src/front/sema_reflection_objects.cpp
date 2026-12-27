// MIT License, see LICENSE
// Included by sema_reflection.cpp within the parser namespace.

// The same storage can designate the complete object, an array element,
// a base or a field. Rebuild a typed lvalue instead of retagging the root
// variable; both the offset and the actual object's cv-qualification matter.
Expr* Parser::reflected_subobject(Var* v, Type* ty, i64 offset, SrcLoc loc, u32 path) {
    if (offset < 0 || u64(offset) > v->ty->size) return nullptr;
    Expr* root = var_ref(v, loc);
    if (v->is_const) root->ty = Types::qual(root->ty, Type::cv_const);
    auto find = [&](auto& self, Expr* obj, u32 off) -> Expr* {
        Type* t = obj->ty;
        if (!off && same_type(t, ty)) return obj;
        if (off >= t->size) return nullptr;
        if (t->kind == TypeKind::Array) {
            if (!t->base->size) return nullptr;
            u32 i = off / t->base->size;
            Expr* elem = index(obj, int_lit(i, ulong_type, loc), loc);
            elem->ty = Types::qual(t->base, t->cv);
            return self(self, elem, off % t->base->size);
        }
        if (!t->is_class() || !t->sd) return nullptr;
        if (t->sd->is_union) {
            for (u32 id = path; id; id = member_paths_[id - 1].parent) {
                const auto& step = member_paths_[id - 1];
                if (step.owner->sd != t->sd || step.offset != u32(offset) - off) continue;
                for (const Field& f : t->sd->fields)
                    if (f.name == step.name && !f.bit_width && off >= f.offset && off - f.offset < f.ty->size)
                        return self(self, member(obj, f, f.offset), off - f.offset);
            }
            return nullptr;
        }
        for (const auto& base : t->sd->bases)
            if (off >= base.offset && off - base.offset < base.ty->size)
                if (Expr* found = self(self, member(obj, base.offset, base.ty), off - base.offset)) return found;
        for (const Field& f : t->sd->fields) {
            if (f.in_union || f.bit_width || f.ty->kind == TypeKind::Ref) continue;
            if (off >= f.offset && off - f.offset < f.ty->size)
                if (Expr* found = self(self, member(obj, f, f.offset), off - f.offset)) return found;
        }
        return nullptr;
    };
    return find(find, root, u32(offset));
}

Expr* Parser::reflect_object_at(Var* v, Type* ty, i64 offset, SrcLoc loc, u32 path) {
    if (!v || !v->global || v->tls || v->is_temp || v->ty->kind == TypeKind::Ref
        || meta_literal_objects_.contains(v) || meta_extended_temporaries_.contains(v)) return nullptr;
    if (!offset && same_type(v->ty, ty)) return reflect_object_var(v, loc);
    Expr* value = reflected_subobject(v, ty, offset, loc, path);
    if (!value) return nullptr;
    MetaEntity m{MetaKind::Object, value->ty};
    m.variable = v;
    m.value = offset;
    m.index = path;
    return reflect_entity(m, loc);
}

Expr* Parser::reflect_object_var(Var* v, SrcLoc loc) {
    if (v && v->ty->kind == TypeKind::Ref) {
        if (v->relocs.size() == 1 && !v->relocs[0].addend && meta_extended_temporaries_.contains(v->relocs[0].target))
            return reflect_object_var(v->relocs[0].target, loc);
        return reflect_object_expr(var_ref(v, loc), loc);
    }
    if (!v || !v->global || v->tls || v->is_temp || meta_literal_objects_.contains(v))
        fatal(loc, "reflection requires an object with static storage duration");
    Type* t = v->ty;
    if (v->is_const || v->cv & Var::obj_const) t = Types::qual(t, Type::cv_const);
    if (v->cv & Var::obj_vol) t = Types::qual(t, Type::cv_volatile);
    MetaEntity m{MetaKind::Object, t};
    m.variable = v;
    return reflect_entity(m, loc);
}

Expr* Parser::reflect_object_expr(Expr* e, SrcLoc loc) {
    if ((e->kind == ExprKind::Var || (e->kind == ExprKind::Int && e->var)) && e->var->global)
        return reflect_object_var(e->var, loc);
    if (e->is_lvalue() && e->ty->kind != TypeKind::Func && !e->bit_width) {
        ConstVal value = const_value(e, ConstVal::Address);
        if (value.kind == ConstVal::Sym)
            if (Expr* result = reflect_object_at(value.var, e->ty, value.i, loc, value.member_path)) return result;
        if (fn_ && fn_->constexpr_kind == 3)
            return defer_reflection("#object", addr_of(e), loc);
    }
    if (e->kind == ExprKind::Str && fn_ && fn_->constexpr_kind == 3)
        return defer_reflection("#object", addr_of(e), loc);
    fatal(loc, "'reflect_object' requires a static object lvalue");
}

bool Parser::live_reflected_local(const MetaEntity& m) const {
    Var* v = m.variable;
    return fn_ && m.function == fn_ && v->name < table_.size()
        && any_of(table_[v->name], [&](const Entry& entry) { return entry.kind == EntryKind::Var && entry.p == v; });
}

// A function template body may be parsed after its point of instantiation.
// Remember only constant scalar values that were usable there. A reflection
// of the declaration alone cannot extend the lifetime of a local object.
void Parser::note_local_args(Func* f, const Vec<TArg>& args) {
    if (!f || !fn_ || !meta_info_) return;
    for (const TArg& a : args) {
        if (a.vty != meta_info_ || a.value <= 0 || u64(a.value) > meta_entities_.size()) continue;
        const auto& m = meta_entities_[usize(a.value - 1)];
        if (m.kind != MetaKind::Variable || !m.variable || m.variable->global) continue;
        Var* v = m.variable;
        if (!v->const_init || !v->ty->is_arith() || (v->cv & Var::obj_vol)) continue;
        if (live_reflected_local(m) || meta_local_args_.contains({fn_, v})) meta_local_args_.insert({f, v});
    }
}

Expr* Parser::reflection_object_query(StringView name, MetaEntity m, Type* result, SrcLoc loc) {
    bool object = m.kind == MetaKind::Object;
    bool var = m.kind == MetaKind::Variable;
    if (name == "#span_data" || name == "#span_size") {
        if (!var || !meta_promoted_arrays_.contains(m.variable)) fatal(loc, "invalid promoted array");
        Type* t = m.variable->ty;
        i64 size = t->kind == TypeKind::Array ? t->count : 0;
        if (name == "#span_size" || !size) return int_lit(size, result, loc);
        return reflection_extract(m, result, loc);
    }
    if (name == "is_object") return int_lit(object, bool_type, loc);
    if (object) {
        if (name == "type_of") return reflect_entity({MetaKind::Type, m.owner}, loc);
        if (name == "has_identifier" || name == "has_parent") return int_lit(0, bool_type, loc);
        if (name == "identifier_of" || name == "parent_of") return meta_failure(loc, "an object has no name or parent");
    }
    if (name == "object_of") {
        if (object) return reflect_entity(m, loc);
        if (!var) return meta_failure(loc, "'object_of' requires an object or variable");
        return reflect_object_var(m.variable, loc);
    }
    if (var && !m.variable->global && (name == "constant_of" || name == "extract")) {
        Var* v = m.variable;
        // A reflection of a declaration can outlive its object. Retaining a
        // folded initializer is not evidence that the object is still alive.
        bool active = live_reflected_local(m);
        if (!active && v != meta_active_local_
            && ((name == "extract" && result->kind == TypeKind::Ref) || !meta_local_args_.contains({fn_, v})))
            return meta_failure(loc, "reflected variable is outside its lifetime");
        if (active && fn_->constexpr_kind == 3) {
            Expr* value = var_ref(v, loc);
            if (name == "extract" && result->kind == TypeKind::Ref) {
                Type* target = Types::pointee(result);
                if (!same_type(target, value->ty) || (value->ty->cv & ~target->cv))
                    return meta_failure(loc, "reference extraction requires a qualification-compatible object type");
                value->ty = target;
                value->xvalue = result->rref;
                return value;
            }
            Expr* c = value->ty->kind == TypeKind::Array ? promote_value(value, false, false, false, loc)
                                                        : reflect_constant_expr(value, loc);
            return name == "constant_of" ? c : reflection_query("extract", c, nullptr, result, loc);
        }
    }
    if (name == "constant_of") {
        if (m.kind == MetaKind::Value) return reflect_entity(m, loc);
        if (m.kind == MetaKind::Function) {
            Func* f = m.function;
            if (f->is_ctor || f->method == S_dtor || entity_deleted(f)
                || (f->cls && !f->is_static && !f->xobj))
                return meta_failure(loc, "'constant_of' requires a function usable without an implicit object");
            return reflect_entity(m, loc);
        }
        if ((var || (object && same_type(m.owner, m.variable->ty))) && meta_promoted_arrays_.contains(m.variable)) {
            MetaEntity promoted{MetaKind::Variable, void_type};
            promoted.variable = m.variable;
            return reflect_entity(promoted, loc);
        }
        if (m.kind == MetaKind::Enumerator)
            return reflect_constant_expr(int_lit((*enum_scope(m.owner))[m.index].second, m.owner, loc), loc);
        if (!object && !var) return meta_failure(loc, "'constant_of' requires a constant or typed entity");
        if (m.variable->ty->kind == TypeKind::Ref) m = reflected(reflect_object_var(m.variable, loc));
        if (!m.variable->const_init && !m.variable->const_agg && !m.variable->is_const)
            return meta_failure(loc, "object is not usable in a constant expression");
        Expr* value = m.kind == MetaKind::Object ? reflection_value(m, loc) : var_value(m.variable, loc);
        if (value->ty->kind == TypeKind::Array) return promote_value(value, false, false, false, loc);
        return reflect_constant_expr(value, loc);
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
        return meta_failure(loc, "incompatible pointer type in 'extract'");
    };
    if (m.kind == MetaKind::Function) {
        Func* f = m.function;
        if (f->is_ctor || f->method == S_dtor || entity_deleted(f) || f->constexpr_kind == 3)
            return meta_failure(loc, "cannot take the address of this function");
        deduce_ret_now(f);
        use(f);
        return convert_pointer(f->cls && !f->is_static && !f->xobj ? member_fn_pointer(f, f->cls, loc)
                                                                    : func_address(f, loc));
    }
    if (m.kind == MetaKind::Member) {
        const Field& field = m.owner->sd->fields[m.index];
        if (field.bit_width || field.ty->kind == TypeKind::Ref)
            return meta_failure(loc, "a bit-field or reference member has no member pointer");
        u8 cv = u8((field.is_const ? Type::cv_const : 0) | (field.is_volatile ? Type::cv_volatile : 0));
        Type* member = member_ptr_type(m.owner, Types::qual(field.ty, cv));
        return convert_pointer(int_lit(field.offset + 1, member, loc));
    }
    if (m.kind == MetaKind::Variable) {
        Var* v = m.variable;
        if (!v->const_init && !v->const_agg && !v->is_const && v->ty->kind != TypeKind::Ref)
            return meta_failure(loc, "variable is not usable in a constant expression");
        if (target->kind != TypeKind::Ref && v->ty->kind == TypeKind::Array && !meta_promoted_arrays_.contains(v)) {
            Expr* promoted = promote_value(var_ref(v, loc), false, false, false, loc);
            return reflection_extract(reflected(promoted), result, loc);
        }
        if (target->kind == TypeKind::Ref || v->ty->kind == TypeKind::Array)
            m = reflected(reflect_object_var(v, loc));
        else m = reflected(reflect_constant_expr(var_value(v, loc), loc));
    }
    if (m.kind == MetaKind::Object && target->kind == TypeKind::Ref) {
        Type* u = Types::pointee(target);
        if (!same_type(u, m.owner) || (m.owner->cv & ~u->cv))
            return meta_failure(loc, "reference extraction requires a qualification-compatible object type");
        Expr* e = reflection_value(m, loc);
        e->ty = u;
        e->xvalue = target->rref;
        return e;
    }
    if (m.kind != MetaKind::Value && m.kind != MetaKind::Object)
        return meta_failure(loc, "cannot extract a value from this reflection");
    if (m.kind == MetaKind::Object && !m.variable->const_init && !m.variable->const_agg && !m.variable->is_const)
        return meta_failure(loc, "object is not usable in a constant expression");
    Expr* value = reflection_value(m, loc);
    if (m.owner->kind == TypeKind::Array && target->is_ptr()) return convert_pointer(decay(value));
    if (is_captureless(m.owner) && target->is_ptr() && !target->mem_of && target->base->kind == TypeKind::Func) {
        if (!converts(value, target)) return meta_failure(loc, "closure is not convertible to this function pointer");
        return closure_to_fn_ptr(m.owner, target->base, loc);
    }
    if ((m.owner->is_ptr() && !m.owner->nullp) || m.owner->mem_of) return convert_pointer(value);
    if (!same_type_exact(target, Types::unqual(m.owner))) return meta_failure(loc, "extraction requires the declared type");
    if (m.kind == MetaKind::Value) return value;
    if (target->is_class()) {
        Vec<Expr*> args{value};
        return finish_class_cast(target, args, nullptr, false, loc);
    }
    if ((m.variable->is_const || (m.variable->cv & Var::obj_const)) && !(m.owner->cv & Type::cv_const))
        return meta_failure(loc, "mutable subobject is not usable in a constant expression");
    return value;
}
