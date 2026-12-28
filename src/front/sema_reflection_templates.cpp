// MIT License, see LICENSE
// Included by sema_reflection.cpp within the parser namespace.

// Anonymous unions are flattened by layout and do not carry their own
// member expressions. Keep them out of template object interning.
static bool reflection_has_anonymous_union(Type* t) {
    t = t->elem();
    if (!t->is_class() || !t->sd) return false;
    if (t->sd->is_union && !t->sd->user_class) return true;
    for (const BaseSpec& b : t->sd->bases)
        if (reflection_has_anonymous_union(b.ty)) return true;
    for (const Field& f : t->sd->fields)
        if (f.in_union || reflection_has_anonymous_union(f.ty)) return true;
    return false;
}

Expr* Parser::defer_reflection(StringView op, Expr* arg, SrcLoc loc) {
    Expr* expr = mk(ExprKind::Reflection, meta_info_, loc);
    expr->ival = interner().intern(op);
    expr->a = arg;
    if (op == "#object" || op == "#function" || op == "#pointer" || op == "#aggregate" || op == "#checked_copy")
        reflection_cleanup(expr);
    return expr;
}

Expr* Parser::reflect_constant_object(Var* v, SrcLoc loc) {
    for (const auto& r : v->relocs)
        if (r.string_index >= 0 || !r.target || !r.target->global || r.target->tls || r.target->is_temp
            || meta_literal_objects_.contains(r.target) || meta_extended_temporaries_.contains(r.target))
            fatal(loc, "invalid pointer in reflected constant");
    return reflect_object_var(v, loc);
}

Expr* Parser::reflect_constant_expr(Expr* e, SrcLoc loc) {
    Type* t = Types::unqual(unref(e->ty));
    if (t->is_class()) {
        Expr* type = reflect_entity({MetaKind::Type, t}, loc);
        if (!evaluate_reflection_type("is_structural_type", type->ival, 0, loc)->ival
            || !trait_value("is_copy_constructible", {t}))
            fatal(loc, "'reflect_constant' requires a copyable structural type");
        if (reflection_has_anonymous_union(t)) fatal(loc, "cannot determine the active union member for reflection");
        bool checked = !trait_value("is_trivially_copy_constructible", {t});
        if ((fn_ && fn_->constexpr_kind == 3) || checked) {
            usize mark = temps_.size();
            Var* value = new_temp(t, loc);
            Expr* init = init_object(value, e, loc);
            if (!init) fatal(loc, "cannot initialize reflected constant");
            temp_dtor(value);
            Expr* obj = checked ? checked_template_copy(value, init, loc) : comma(init, var_ref(value, loc));
            Expr* r = defer_reflection("#aggregate", obj, loc);
            if (fn_ && fn_->constexpr_kind == 3) return r;
            i64 id;
            if (!constant_int(r, &id)) fatal(loc, "invalid copy of a template parameter object");
            temps_.resize(mark);
            return int_lit(id, meta_info_, loc);
        }
        return reflect_constant_object(nttp_object(t, e, loc), loc);
    }
    if (e->kind == ExprKind::FuncRef) {
        if (e->fn->next_overload || template_refs_.contains(e->fn) || overload_refs_.contains(e)
            || mixed_refs_.contains(e)) fatal(loc, "cannot reflect an unresolved overload set");
        return reflect_constant_expr(func_address(e->fn, loc), loc);
    }
    if (t->kind == TypeKind::Array) return reflect_constant_expr(rvalue(e), loc);
    if (t->is_ptr() && !t->nullp && !t->mem_of) {
        ConstVal c = const_value(e);
        if (c.kind == ConstVal::None && fn_ && fn_->constexpr_kind == 3)
            return defer_reflection("#pointer", e, loc);
        MetaEntity m{MetaKind::Value, t, c.member_path, nullptr, c.i};
        if (c.kind == ConstVal::Sym && c.var && c.var->global && !c.var->tls && !c.var->is_temp
            && c.i >= 0 && u64(c.i) <= c.var->ty->size
            && !meta_literal_objects_.contains(c.var) && !meta_extended_temporaries_.contains(c.var))
            m.variable = c.var;
        else if (c.kind != ConstVal::Int || (c.i && t->base->kind != TypeKind::Func)) {
            if (fn_ && fn_->constexpr_kind == 3) return defer_reflection("#pointer", e, loc);
            fatal(loc, "invalid pointer in reflected constant");
        }
        return reflect_entity(m, loc);
    }
    if (t->is_float()) {
        f64 d;
        if (!const_eval_float(e, &d)) {
            if (!fn_ || fn_->constexpr_kind != 3) fatal(loc, "expected a constant floating-point value");
            Expr* expr = defer_reflection("#constant", e, loc);
            expr->b = reflect_entity({MetaKind::Type, t}, loc);
            return expr;
        }
        i64 bits;
        std::memcpy(&bits, &d, sizeof bits);
        return reflect_entity({MetaKind::Value, t, 0, nullptr, bits}, loc);
    }
    if (!t->is_integer() && !t->nullp && !t->mem_of) fatal(loc, "unsupported type in 'reflect_constant'");
    return reflection_query("#constant", e, reflect_entity({MetaKind::Type, t}, loc), meta_info_, loc);
}

Expr* Parser::reflection_value(MetaEntity m, SrcLoc loc) {
    if (m.kind == MetaKind::Object) {
        Expr* e = reflected_subobject(m.variable, m.owner, m.value, loc, m.index);
        if (!e) return meta_failure(loc, "invalid reflected subobject");
        e->ty = m.owner;
        return e;
    }
    if (m.variable) {
        if (m.index) {
            const auto& step = member_paths_[m.index - 1];
            Expr* owner = reflected_subobject(m.variable, step.owner, step.offset, loc, step.parent);
            if (!owner || u32(m.value) - step.start > step.size) return meta_failure(loc, "invalid reflected member pointer");
            Expr* e = nullptr;
            for (const auto& f : step.owner->sd->fields)
                if (f.name == step.name) e = member(owner, f, f.offset);
            if (!e) return meta_failure(loc, "invalid projected subobject");
            if (u32(m.value) != step.start) e = member(e, u32(m.value) - step.start, m.owner->base);
            return cast(addr_of(e), m.owner);
        }
        Expr* root = var_ref(m.variable, loc);
        if (m.value) root = member(root, u32(m.value), m.owner->base);
        return cast(addr_of(root), m.owner);
    }
    if (m.owner->is_float()) {
        Expr* e = mk(ExprKind::Float, m.owner, loc);
        std::memcpy(&e->fval, &m.value, sizeof m.value);
        return e;
    }
    return int_lit(m.value, m.owner, loc);
}

Expr* Parser::splice_template(TemplateDef* td, Expr* object, SrcLoc loc) {
    if (td && !object && td->ns == meta_namespace_.value && meta_query_templates_.contains(td->name))
        return reflection_builtin_call(interner().name(td->name), false, loc);
    if (!td || td->is_class || td->is_ctor || (object && !td->owner))
        fatal(loc, "expected a function or variable template in expression splice");
    bool explicit_args = is(Tok::Lt);
    Vec<TArg> given;
    if (explicit_args) given = parse_template_arg_list(td);
    if (td->is_var) {
        if (!explicit_args) fatal(loc, "a variable template splice requires a template argument list");
        MetaEntity m = reflected(reflect_nonclass_specialization(td, std::move(given), loc));
        return entity_splice(m, object, loc);
    }
    if (object) object = splice_object(object, td->owner, loc);
    if (td->lambda_sig && td->owner && td->owner->sd->is_closure) {
        if (!object || !is(Tok::LParen)) fatal(loc, "a generic lambda template splice requires an object and a call");
        return finish_lambda_template_call(object, given, parse_args(), loc);
    }
    if (td->owner && !td->is_static && !td->xobj && !object)
        fatal(loc, "member template splice requires an object");
    if (is(Tok::LParen)) {
        if (object && (!td->is_static || td->xobj))
            return finish_member_template_call(object, {td}, given, parse_args(), loc);
        Vec<Expr*> args = parse_args();
        // A reflection designates one declaration. Ordinary lookup would
        // also consider later overloads and names from other namespaces.
        Vec<Func*> candidates;
        if (!ruled_out(td, args) && deduce(td, args, given))
            if (Func* f = instantiate_func(td, given)) candidates.push_back(f);
        Func* f = pick_overload(candidates, args, loc, "spliced function template", td->name);
        Expr* call = call_func(f, std::move(args), loc);
        return object ? comma(object, call) : call;
    }
    if (object && !td->is_static) fatal(loc, "member template splice requires a call");
    Expr* fn = fn_template_value(td, given, explicit_args, loc, true);
    return object ? comma(object, fn) : fn;
}

Expr* Parser::reflection_template_call(StringView name, SrcLoc loc) {
    bool subst = name == "substitute" || name == "can_substitute";
    if (!subst && name != "reflect_constant" && name != "reflect_object" && name != "reflect_function")
        return nullptr;
    Type* explicit_type = nullptr;
    if (name == "reflect_constant" && accept(Tok::Lt)) {
        explicit_type = type_name();
        close_angle();
        if (explicit_type->cv || explicit_type->kind == TypeKind::Ref || explicit_type->kind == TypeKind::Array
            || explicit_type->kind == TypeKind::Func || explicit_type->kind == TypeKind::Void)
            fatal(loc, "'reflect_constant' requires a cv-unqualified object type");
    }
    expect(Tok::LParen);
    Expr* e = assignment();
    if (!subst) {
        expect(Tok::RParen);
        if (name == "reflect_object") return reflect_object_expr(e, loc);
        if (name == "reflect_function") {
            bool indirect = e->kind == ExprKind::Deref && e->ty->kind == TypeKind::Func;
            Func* f = e->kind == ExprKind::FuncRef ? e->fn : nullptr;
            if (indirect) {
                if (fn_ && fn_->constexpr_kind == 3) return defer_reflection("#function", e->a, loc);
                ConstVal c = const_value(e->a);
                if (c.kind == ConstVal::Int && c.i >= first_func_id) f = func_of_id(c.i);
                if (c.kind == ConstVal::Sym && c.var && !c.i)
                    for (auto [target, slot] : prog_.native_callbacks)
                        if (slot == c.var) { f = target; break; }
            }
            if (!f || f->is_ctor || f->method == S_dtor || entity_deleted(f)
                || (!indirect && (f->next_overload || template_refs_.contains(f))) || overload_refs_.contains(e)
                || mixed_refs_.contains(e) || (f->cls && !f->is_static && !f->xobj))
                fatal(loc, "'reflect_function' requires an unambiguous function");
            return reflect_entity(reflected_function(f), loc);
        }
        if (explicit_type && !same_type(explicit_type, e->ty)) {
            if (!converts(e, explicit_type)) fatal(loc, "cannot initialize the parameter of 'reflect_constant'");
            if (explicit_type->is_class()) {
                Vec<Expr*> args{e};
                e = finish_class_cast(explicit_type, args, nullptr, false, loc);
            } else e = convert_arg(e, explicit_type);
        }
        return reflect_constant_expr(e, loc);
    }
    if (Types::unqual(e->ty) != meta_info_) fatal(e->loc, "expected std::meta::info");
    expect(Tok::Comma);
    Expr* range = reflection_info_range(loc);
    expect(Tok::RParen);
    return reflection_query(name, e, range, name == "can_substitute" ? bool_type : meta_info_, loc);
}

Expr* Parser::reflect_specialization(TemplateDef* td, const Vec<TArg>& args, Type* type, SrcLoc loc) {
    if (!td->is_alias || (td->runtime && td == named_template("basic_string_view")))
        return reflect_entity({MetaKind::Type, type}, loc);
    // Alias specializations can have equal target types and different argument
    // lists. Preserve their identities until an explicit dealias().
    String key = targ_key(args);
    for (const auto& other : meta_entities_)
        if (other.kind == MetaKind::Type && other.tmpl == td && targ_key_view(meta_alias_args_.at(other.index)) == key)
            return reflect_entity(other, loc);
    meta_aliases_.push_back({td->name, td->runtime ? usize(qual_std) : td->ns});
    usize index = meta_aliases_.size();
    meta_alias_args_[index] = args;
    return reflect_entity({MetaKind::Type, type, index, td}, loc);
}

Expr* Parser::reflect_template_arguments(TemplateDef* td, const Vec<TArg>& args, SrcLoc loc) {
    Vec<Expr*> elements;
    for (usize i = 0; i < args.size(); ++i) {
        auto add = [&](const TArg& a) {
            if (a.fn) {
                Expr* fn = a.ref_param ? reflect_entity(reflected_function(a.fn), loc)
                                       : reflect_constant_expr(func_address(a.fn, loc), loc);
                elements.push_back(fn);
                return;
            }
            if (a.obj && (a.ref_param || a.ref || a.obj->ty->is_class())) {
                elements.push_back(reflect_object_var(a.obj, loc));
                return;
            }
            if (a.obj && a.obj->nttp && a.obj->ty->is_ptr()) {
                elements.push_back(reflect_constant_expr(var_ref(a.obj, loc), loc));
                return;
            }
            if (a.obj && a.obj->nttp && a.obj->ty->is_float()) {
                Type* t = Types::unqual(a.obj->ty);
                const auto& bytes = a.obj->data;
                f64 value;
                if (t->kind == TypeKind::Float && bytes.size() == sizeof(f32)) {
                    f32 f;
                    std::memcpy(&f, bytes.data(), sizeof f);
                    value = f;
                } else if (t->kind == TypeKind::Double && bytes.size() == sizeof(f64))
                    std::memcpy(&value, bytes.data(), sizeof value);
                else fatal(loc, "unsupported floating-point template argument");
                i64 bits;
                std::memcpy(&bits, &value, sizeof bits);
                elements.push_back(reflect_entity({MetaKind::Value, t, 0, nullptr, bits}, loc));
                return;
            }
            if (a.vph || a.obj) fatal(loc, "unsupported template argument in reflection");
            if (a.tt) elements.push_back(reflect_entity({MetaKind::Template, void_type, 0, a.tt}, loc));
            else if (a.ty) elements.push_back(reflect_entity({MetaKind::Type, a.ty}, loc));
            else {
                Type* t = a.vty ? a.vty : nttp_declared_int(td, tparam_at(td, i));
                if (!t) t = int_type; // an int NTTP carries no separate type marker
                elements.push_back(reflect_entity({MetaKind::Value, t, 0, nullptr, a.value}, loc));
            }
        };
        const auto& a = args[i];
        if (!is_arg_pack(a.ty)) add(a);
        else for (Type* type : a.ty->params) {
            TArg item;
            if (type->ntv) {
                item.value = type->count;
                item.vty = type->base;
                item.vph = type->vph;
                item.obj = type->nt_obj;
                item.fn = type->nt_fn;
                item.ref_param = type->nt_ref;
            } else if (type->kind == TypeKind::Void && type->tmpl) item.tt = type->tmpl;
            else item.ty = type;
            add(item);
        }
    }
    meta_ranges_.push_back(std::move(elements));
    return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
}

bool Parser::reflection_template_arg(TemplateDef* td, Vec<TArg>& args, MetaEntity m, SrcLoc loc) {
    const auto* p = tparam_at(td, args.size());
    if (!p) return false;
    TArg a;
    if (p->is_template) {
        if (m.kind != MetaKind::Template || !m.tmpl->is_class || !tt_arg_fits(*p, m.tmpl)) return false;
        // The template template argument must accept the parameter list in
        // the declaration, including the kinds of repeated parameters.
        if (p->ttp_pos) {
            TemplateDef* head = ttp_heads_[p->ttp_pos];
            if (!head) {
                SavedState st = save();
                pos_ = p->ttp_pos;
                head = parse_template_header();
                restore(st);
                ttp_heads_[p->ttp_pos] = head;
            }
            for (usize j = 0; j < max(head->params.size(), m.tmpl->params.size()); ++j) {
                auto expected = tparam_at(head, j), actual = tparam_at(m.tmpl, j);
                if (!expected) {
                    if (!actual->is_pack && !actual->dflt_pos) return false;
                } else if (!actual) {
                    if (!expected->is_pack) return false;
                } else if (actual->is_type != expected->is_type || actual->is_template != expected->is_template)
                    return false;
            }
        }
        a.tt = m.tmpl;
    } else if (p->is_type) {
        if (m.kind != MetaKind::Type) return false;
        a.ty = m.owner;
    } else {
        if (m.kind == MetaKind::Variable) m = reflected(reflect_object_var(m.variable, loc));
        if (m.kind != MetaKind::Value && m.kind != MetaKind::Enumerator && m.kind != MetaKind::Object
            && m.kind != MetaKind::Function) return false;
        if (m.kind == MetaKind::Object && m.owner->kind == TypeKind::Array) {
            // Preserve the array bound through deduction of a structural
            // class parameter, e.g. template<FixedString S>.
            if (Type* ct = nttp_class_type(td, args.size())) {
                if (!m.variable->const_agg && !m.variable->is_const) return false;
                args.push_back({nullptr, 0, nttp_object(ct, reflection_value(m, loc), loc)});
                return true;
            }
        }
        auto i = usize(p - td->params.data());
        bool automatic = p->type_pos && toks_[p->type_pos].kind == Tok::KwAuto;
        Func* fn = m.kind == MetaKind::Function ? m.function : nullptr;
        if (m.kind == MetaKind::Value && m.owner->is_ptr() && !m.owner->nullp && !m.owner->mem_of
            && m.owner->base->kind == TypeKind::Func)
            fn = nttp_default_func(reflection_value(m, loc));
        Type* dest = automatic ? (fn ? ptr(visible_func_type(fn)) : m.owner) : nttp_declared_int(td, p);
        if (!dest && p->type_pos) dest = nttp_param_type(td, args, i, true);
        if (!dest) return false;
        dest = Types::unqual(dest);
        if (automatic && toks_[p->type_pos+1].kind == Tok::Amp)
            dest = ref(fn ? visible_func_type(fn) : m.owner);
        if (fn) {
            if ((fn->cls && !fn->is_static && !fn->xobj) || entity_deleted(fn) || fn->is_ctor || fn->method == S_dtor)
                return false;
            if ((dest->kind != TypeKind::Ref && dest->kind != TypeKind::Ptr) || dest->mem_of
                || dest->base->kind != TypeKind::Func || !same_or_drops_nx(visible_func_type(fn), dest->base)) return false;
            if (dest->kind == TypeKind::Ref && m.kind != MetaKind::Function) return false;
            a.fn = fn;
            a.value = i64(reinterpret_cast<uptr>(fn));
            a.fn_throws = fn->is_noexcept && !dest->base->nx;
            a.ref_param = dest->kind == TypeKind::Ref ? ref_nttp_mark : 0;
        } else if (dest->kind == TypeKind::Ref) {
            if (m.kind != MetaKind::Object || dest->rref || !same_type(dest->base, m.owner)
                || (m.owner->cv & ~Types::obj_cv(dest))) return false;
            a.obj = m.value || !same_type(m.owner, m.variable->ty)
                ? nttp_global(ref(m.owner), m.variable, m.value, m.index) : m.variable;
            a.ref = a.obj->ty->kind != TypeKind::Ref;
            a.ref_param = Types::obj_cv(dest) & Type::cv_const ? ref_nttp_const : ref_nttp_mark;
        } else if (dest->is_class() || is_ctad_placeholder(dest)) {
            // As for an ordinary NTTP, the argument initializes the parameter
            // by copy-initialization. Its type need not equal the destination.
            if (m.kind == MetaKind::Object && !m.variable->const_agg && !m.variable->is_const) return false;
            Override lazy(decl_types_lazy_, false);
            complete_grown(dest);
            Expr* arg = m.kind == MetaKind::Enumerator
                ? int_lit((*enum_scope(m.owner))[m.index].second, m.owner, loc)
                : reflection_value(m, loc);
            a.obj = nttp_object(dest, arg, loc);
        } else if (m.kind == MetaKind::Object) {
            if (m.owner->is_class() || (!m.variable->is_const && !m.variable->const_init)) return false;
            Expr* c = reflect_constant_expr(reflection_value(m, loc), loc);
            return reflection_template_arg(td, args, reflected(c), loc);
        } else if (m.variable) {
            if (!dest->is_ptr() || !qual_converts(m.owner, dest)) return false;
            a.obj = nttp_global(dest, m.variable, m.value, m.index);
            a.obj->nttp = true;
        } else if (m.owner->is_float()) {
            if (!same_type(dest, m.owner)) return false;
            a.obj = nttp_address_or_float_global(td, i, reflection_value(m, loc));
        } else {
            if (dest->is_enum || scoped_enum(m.owner) || !dest->is_integer() || !m.owner->is_integer())
                if (!same_type(dest, m.owner)) return false;
            a.value = m.kind == MetaKind::Value ? m.value : (*enum_scope(m.owner))[m.index].second;
            if (dest->is_integer()) {
                // A converted constant expression must not narrow the value.
                i64 before = a.value;
                if (before < 0 && dest->is_unsigned() != m.owner->is_unsigned()) return false;
                nttp_convert(a, dest);
                if (a.value != before) return false;
                if (dest == int_type) a.vty = nullptr;
            } else a.vty = dest;
        }
    }
    args.push_back(a);
    return true;
}

bool Parser::valid_reflected_specialization(Func* f) {
    if (!f || any_of(f->ty->params, [](Type* p) { return p->kind == TypeKind::Void; })) return false;
    // A function declaration with a placeholder return type is insufficient
    // until deduction from a reachable definition succeeds.
    deduce_ret_now(f);
    Type* r = f->ty->base;
    return r != auto_ret_ && r != auto_ref_ret_ && r != decltype_auto_ret_;
}

Expr* Parser::evaluate_reflection_template(StringView name, i64 arg, i64 aux, SrcLoc loc) {
    if (name == "#constant") {
        Type* t = meta_entities_.at(usize(aux - 1)).owner;
        return reflect_entity({MetaKind::Value, t, 0, nullptr, arg}, loc);
    }
    if (name != "substitute" && name != "can_substitute") return nullptr;
    if (arg <= 0 || u64(arg) > meta_entities_.size() || meta_entities_[arg - 1].kind != MetaKind::Template)
        return meta_failure(loc, "'{}' requires a reflection of a template", name);
    if (aux <= 0 || u64(aux) > meta_ranges_.size()) fatal(loc, "expected reflection range");
    TemplateDef* td = meta_entities_[arg - 1].tmpl;
    if (td->ns == meta_namespace_.value && meta_query_templates_.contains(td->name))
        fatal(loc, "cannot instantiate a built-in reflection query as a user template");
    ConceptDef* concept_def = nullptr;
    if (meta_concepts_.contains(td)) {
        auto it = concept_defs_.find(td->name);
        if (it != concept_defs_.end()) concept_def = it->second;
        while (concept_def && concept_def->td != td) concept_def = concept_def->other;
        if (!concept_def) return meta_failure(loc, "definition of reflected concept is unavailable");
    }
    Vec<MetaEntity> supplied;
    for (Expr* e : meta_ranges_[aux - 1]) {
        if (e->kind == ExprKind::Int && !e->ival)
            return meta_failure(loc, "invalid argument to {}", name);
        MetaEntity m = reflected(e);
        if (m.kind != MetaKind::Type && m.kind != MetaKind::Value && m.kind != MetaKind::Enumerator
            && m.kind != MetaKind::Template && m.kind != MetaKind::Object && m.kind != MetaKind::Variable
            && m.kind != MetaKind::Function)
            return meta_failure(loc, "invalid argument to {}", name);
        if (m.kind == MetaKind::Function && (m.function->is_ctor || m.function->method == S_dtor))
            return meta_failure(loc, "a constructor or destructor cannot be a template argument to '{}'", name);
        supplied.push_back(m);
    }
    Vec<TArg> args;
    Type* type = nullptr;
    Func* function = nullptr;
    auto substitute = [&]() {
        for (auto m : supplied) if (!reflection_template_arg(td, args, m, loc)) return false;
        args = template_args(td, std::move(args));
        if (td->constraints() && !check_constraints(td, args)) return false;
        // A well-formed concept-id may evaluate to false. can_substitute
        // tests whether the template-id can be formed, not its truth value.
        if (concept_def) return true;
        if (td->is_var) {
            Vec<TArg> given = args;
            return var_template_ref(td, loc, &given, true) != nullptr;
        }
        if (!td->is_class) {
            function = reflect_function_instance(td, args, loc);
            return function != nullptr;
        }
        if (name == "can_substitute" && !td->is_alias) return true;
        Override lazy(decl_types_lazy_, true);
        type = instantiate_class(td, args);
        return type && !is_dependent(type);
    };
    bool valid = softly(substitute);
    // Instantiating the body for return deduction is outside the immediate
    // context. A failed assertion in that body is a hard error.
    if (valid && function) valid = valid_reflected_specialization(function);
    if (name == "can_substitute") return int_lit(valid, bool_type, loc);
    if (!valid) return meta_failure(loc, "invalid substitution into '{}'", interner().name(td->name));
    if (concept_def)
        return reflect_entity({MetaKind::Value, bool_type, 0, nullptr, eval_concept(concept_def, std::move(args))}, loc);
    if (!td->is_class) return reflect_nonclass_specialization(td, std::move(args), loc);
    return reflect_specialization(td, args, type, loc);
}

Func* Parser::reflect_function_instance(TemplateDef* td, Vec<TArg>& args, SrcLoc loc) {
    if (td->lambda_sig && td->owner && td->owner->sd->is_closure) {
        Vec<Expr*> none;
        return instantiate_generic_lambda(td->owner, none, loc, &args);
    }
    return instantiate_func(td, args);
}

Expr* Parser::reflect_nonclass_specialization(TemplateDef* td, Vec<TArg> args, SrcLoc loc) {
    args = template_args(td, std::move(args));
    if (td->constraints() && !check_constraints(td, args))
        fatal(loc, "template constraint failure for '{}'", interner().name(td->name));
    if (td->is_var) {
        Vec<TArg> given = args;
        Expr* v = var_template_ref(td, loc, &given);
        // Some constexpr specializations are normally folded to literals.
        // Materialize with the same key as an ordinary address-of expression.
        if (v == vtmpl_const_expr_ && !v->is_lvalue() && v->ty->is_scalar() && !vtmpl_const_key_.empty())
            v = vtmpl_object(v, loc);
        if (!v || v->kind != ExprKind::Var || !v->var->global)
            fatal(loc, "cannot represent this variable template specialization");
        meta_specialization_args_[v->var] = {td, std::move(args)};
        MetaEntity m{MetaKind::Variable, td->owner ? td->owner : void_type, td->owner ? 0 : td->ns};
        m.variable = v->var;
        if (!lx_.annotation_tokens.empty() && !td->runtime && td->var_init) {
            // Bind the parameters at the declaration, including specializations
            // that normal constant folding materializes only on reflection.
            SavedState st = save();
            push_floor_scope();
            cur_ns_ = td->ns;
            if (td->owner) enter_class_scope(td->owner);
            Vec<TArg> actual = meta_specialization_args_[m.variable].second, partial;
            TemplateDef* pattern = pick_partial(td, actual, partial);
            Vec<Pair<u32, TArg>> bindings;
            if (pattern) pair_params(pattern->params, partial, bindings);
            else pattern = td, pair_params(td->params, actual, bindings);
            bind_template_params(bindings);
            usize from = pattern->pos;
            while (from && (toks_[from - 1].kind == Tok::KwConstexpr || toks_[from - 1].kind == Tok::KwInline
                            || toks_[from - 1].kind == Tok::KwStatic)) --from;
            if (pattern != td && pattern->args_pos) {
                meta_declaration_annotations(m, from);
                if (usize end = targs_end(pattern->args_pos)) meta_declaration_annotations(m, end);
            } else {
                meta_named_annotations(m, td->name, from, pattern->var_init);
            }
            pop_scope();
            restore(st);
        }
        return reflect_entity(m, loc);
    }
    Func* f = reflect_function_instance(td, args, loc);
    if (!valid_reflected_specialization(f))
        fatal(loc, "invalid function template specialization");
    meta_specialization_args_[f] = {td, std::move(args)};
    return reflect_entity(reflected_function(f), loc);
}

Expr* Parser::reflection_specialization_query(StringView name, MetaEntity m, SrcLoc loc) {
    auto pred = [&](bool b) { return int_lit(b, bool_type, loc); };
    if (name.ends_with("_template") && name != "is_template" && name != "is_alias_template"
        && name != "is_class_template") {
        TemplateDef* td = m.kind == MetaKind::Template ? m.tmpl : nullptr;
        if (name == "is_variable_template") return pred(td && td->is_var);
        if (!td || td->is_class || td->is_var) return pred(false);
        if (name == "is_function_template") return pred(true);
        if (name == "is_constructor_template") return pred(td->is_ctor);
        StringView n = meta_function_name(td->name);
        bool op = n.starts_with("operator") && n.size() > 8 && !std::isalnum(u8(n[8])) && n[8] != '_';
        bool literal = op && (n.starts_with("operator \"") || n.starts_with("operator\""));
        bool conv = op && n[8] == ' ' && !literal && !n.starts_with("operator new")
            && !n.starts_with("operator delete") && !n.starts_with("operator co_await");
        return pred(name == "is_conversion_function_template" ? conv
                    : name == "is_literal_operator_template" ? literal : op && !conv && !literal);
    }
    if (name != "has_template_arguments" && name != "template_of" && name != "template_arguments_of"
        && name != "has_identifier" && name != "identifier_of") return nullptr;
    const void* key = nullptr;
    if (m.kind == MetaKind::Function) {
        Func* f = m.function;
        key = f;
        if (!meta_specialization_args_.contains(key) && f->inst_of && f->lazy
            && f->lazy->bindings.size() >= f->inst_of->params.size()) {
            Vec<TArg> args;
            for (usize i = 0; i < f->inst_of->params.size(); ++i) args.push_back(f->lazy->bindings[i].second);
            meta_specialization_args_[key] = {f->inst_of, std::move(args)};
        }
    }
    else if (m.kind == MetaKind::Variable) key = m.variable;
    else return nullptr;
    auto it = meta_specialization_args_.find(key);
    if (it == meta_specialization_args_.end()) return nullptr;
    auto& [td, args] = it->second;
    if (name == "has_identifier") return pred(false);
    if (name == "identifier_of") return meta_failure(loc, "a template specialization has no identifier");
    if (name == "has_template_arguments") return pred(true);
    if (name == "template_of") return reflect_entity({MetaKind::Template, void_type, 0, td}, loc);
    return reflect_template_arguments(td, args, loc);
}

Expr* Parser::reflect_member_template(Type* t, u32 name, usize k, SrcLoc loc) {
    TemplateDef* td = nullptr;
    if (t->sd->is_closure && name == S_operator_call) td = reflect_closure(t, loc);
    for (auto* mt : t->sd->member_templates) {
        if (mt->name != name || mt->is_ctor || friend_tmpls_.contains(mt)) continue;
        if (td && td != mt) fatal(loc, "cannot reflect an unresolved overload set");
        td = mt;
    }
    for (const auto& [sym, nested] : t->sd->nested_templates)
        if (sym == name) td = nested;
    if (!td) return nullptr;
    if (td->is_class && peek(k).kind == Tok::Lt) return nullptr;
    check_member_access(t, name, loc);
    pos_ += k;
    if (is(Tok::Lt)) return reflect_nonclass_specialization(td, parse_template_arg_list(td), loc);
    return reflect_entity({MetaKind::Template, void_type, 0, td}, loc);
}
