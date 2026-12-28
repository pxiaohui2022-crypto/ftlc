// MIT License, see LICENSE

#include "front/parser_impl.h"
#include "sema_members.cpp"

namespace Ftl {
namespace {

Parser::MetaEntity Parser::reflected_function(Func* f) {
    MetaEntity m{MetaKind::Function, f->cls ? f->cls : void_type};
    m.function = f;
    return m;
}

void Parser::note_parameter_names(Func* f, const Vec<Var*>& params) {
    // An unnamed declaration adds no spelling. Two different spellings for
    // the same parameter make its identifier unavailable from that point.
    auto& names = meta_parameter_names_[f];
    names.resize(params.size() - f->hidden);
    auto& sites = meta_function_sites_[f].members;
    sites.resize(names.size());
    for (usize i = 0; i < names.size(); ++i) {
        if (!sites[i].line) sites[i] = params[f->hidden + i]->loc;
        Var* p = params[f->hidden + i];
        u32 sym = meta_pack_parameters_.contains(p) ? 0 : p->name;
        if (sym) names[i] = names[i] && names[i] != sym ? ~u32{0} : sym;
    }
}

Var* Parser::reflected_parameter(Func* f, usize index) {
    // Source parameter positions exclude both the ABI return slot and 'this'.
    usize slot = index + f->hidden;
    if (slot < f->params.size()) return f->params[slot];
    if (f->lazy && slot < f->lazy->params.size()) return f->lazy->params[slot];
    return nullptr;
}

// The evaluation point of default arguments and aggregate member
// initializers is the use site. Preserve it separately from name lookup.
Parser::MetaPoint Parser::reflection_point() {
    if (meta_point_ && fn_ == meta_point_->active) return *meta_point_;
    Func* f = fn_ == consteval_block_fn_ ? reflection_outer_fn_ : fn_;
    if (f == global_init_ || f == trailing_fn_) f = nullptr;
    Type* cls = f && f->cls && f->cls->sd && f->cls->sd->is_closure ? f->cls
        : cur_class_ ? cur_class_ : f && f->cls ? f->cls : body_class_;
    return {fn_, f, cls, body_class_, friend_class_, f ? f->ns : cls ? cls->sd->ns : cur_ns_};
}

Expr* Parser::reflection_scope(StringView name, SrcLoc loc) {
    MetaPoint p = reflection_point();
    if (name == "current_function") {
        if (p.implicit) {
            reflect_specials(p.cls);
            for (const auto& m : meta_members_[p.cls->sd])
                if (m.kind == MetaKind::Function && m.function->is_ctor && m.function->defaults_from(0))
                    return reflect_entity(m, loc);
        }
        if (!p.fn) return reflection_query(name, int_lit(0, meta_info_, loc), nullptr, meta_info_, loc);
        return reflect_entity(reflected_function(p.fn), loc);
    }
    if (name == "current_class") {
        if (!p.cls) return reflection_query(name, int_lit(0, meta_info_, loc), nullptr, meta_info_, loc);
        return reflect_entity({MetaKind::Type, p.cls}, loc);
    }
    return reflect_entity({MetaKind::Namespace, void_type, p.ns}, loc);
}

Expr* Parser::reflect_named_entity(const Entry* entry, usize last, SrcLoc loc) {
    if (!entry) return nullptr;
    if (entry->depth && entry->value == block_extern_mark
        && (entry->kind == EntryKind::Func || entry->kind == EntryKind::Var))
        fatal(loc, "cannot reflect a block-scope extern declaration of '{}'", interner().name(peek(last).sym));
    if (!entry->depth && !entry->member && entry->p
        && (entry->kind == EntryKind::Func || entry->kind == EntryKind::Template)) {
        u32 target = entry->kind == EntryKind::Func ? static_cast<Func*>(entry->p)->ns
                                                     : static_cast<TemplateDef*>(entry->p)->ns;
        // [namespace.udecl] A using-declaration in the enclosing namespace
        // is transparent only through inline or unnamed namespaces.
        while (target != entry->ns) {
            if (!target || target >= nss_.size() || (!nss_[target].inl && nss_[target].sym))
                fatal(loc, "'^^' cannot be applied to a using-declaration");
            target = nss_[target].parent;
        }
    }
    if (entry->kind == EntryKind::EnumConst && entry->p) {
        Type* t = static_cast<Type*>(entry->p);
        // Within the enumerator list, name lookup records the provisional
        // integer type. Its reflection still names the enumerator itself.
        if (!last && enum_open_ && !t->is_enum) t = const_cast<Type*>(enum_open_);
        if (const auto* values = enum_scope(t))
            for (usize i = 0; i < values->size(); ++i)
                if ((*values)[i].first == peek(last).sym) {
                    pos_ += last + 1;
                    return reflect_entity({MetaKind::Enumerator, t, i}, loc);
                }
    }
    if (entry->kind == EntryKind::Template && peek(last + 1).kind == Tok::Lt) {
        TemplateDef* td = static_cast<TemplateDef*>(entry->p);
        usize end = targs_end(pos_ + last + 1);
        if (td->is_class && end && toks_[end].kind == Tok::ColonColon) {
            usize save = pos_;
            pos_ += last + 1;
            Type* t = instantiate_class(td, parse_template_arg_list(td));
            if (Expr* e = reflect_qualified_entity(t, 0, loc)) return e;
            pos_ = save;
        }
    }
    if (entry->kind == EntryKind::Namespace && entry->p && entry->value >= 0) {
        u32 sym = peek(last).sym;
        pos_ += last + 1;
        if (auto it = meta_local_namespaces_.find(entry->p); it != meta_local_namespaces_.end())
            return reflect_entity(it->second, loc);
        return reflect_entity(namespace_alias(sym, entry->ns, usize(entry->value)), loc);
    }
    if (entry->kind == EntryKind::Func) {
        Func* f = static_cast<Func*>(entry->p);
        if (f->next_overload) fatal(loc, "cannot reflect an unresolved overload set");
        pos_ += last + 1;
        return reflect_entity(reflected_function(f), loc);
    }
    if (entry->kind != EntryKind::Var) return nullptr;
    Var* v = static_cast<Var*>(entry->p);
    if (v->nttp) return nullptr;
    if (entry->member && cur_class_)
        if (Expr* e = reflect_class_entity(cur_class_, peek(last).sym, loc)) {
            pos_ += last + 1;
            return e;
        }
    MetaEntity m{MetaKind::Variable, void_type, entry->depth ? 0 : entry->ns};
    if (meta_bindings_.contains(v)) m.kind = MetaKind::StructuredBinding;
    m.variable = v;
    if (entry->depth && fn_ && fn_ != global_init_) {
        m.function = fn_;
        if (v->global) meta_local_names_[v] = peek(last).sym;
    }
    pos_ += last + 1;
    return reflect_entity(m, loc);
}

Expr* Parser::reflect_qualified_entity(Type* t, usize k, SrcLoc loc) {
    while (t && peek(k).kind == Tok::ColonColon
           && (peek(k + 1).kind == Tok::Ident || peek(k + 1).kind == Tok::Tilde)) {
        bool dtor = peek(k + 1).kind == Tok::Tilde;
        u32 name = dtor ? S_dtor : peek(k + 1).sym;
        k += 2;
        if (name == S_operator) {
            usize saved = pos_;
            pos_ += k;
            name = is_type_start(0) || is(Tok::KwBool) ? conversion_name(conversion_type_id()) : operator_name();
            k = pos_ - saved;
            pos_ = saved;
        }
        t = Types::unqual(t);
        complete_grown(t);
        if (t->is_struct() && t->sd) {
            if (dtor) {
                if (peek(k).kind != Tok::Ident) fatal(loc, "expected a class name after '~'");
                u32 sym = peek(k++).sym;
                if (sym != t->sd->name && !(t->sd->tmpl && sym == t->sd->tmpl->name)) {
                    Type* alias = t->sd->nested_named(sym);
                    if (!alias) alias = typedef_named(sym);
                    if (!alias || !alias->is_class() || alias->sd != t->sd)
                        fatal(loc, "destructor name does not match the reflected class");
                }
            }
            if (Expr* e = reflect_member_template(t, name, k, loc)) return e;
            // Resolve the intermediate nested-name-specifier as a type, not a
            // reflected member. This includes inherited aliases and injected
            // base class names, with access checked in the naming class.
            if (!dtor && peek(k).kind == Tok::ColonColon) {
                if (name == t->sd->name || (t->sd->tmpl && name == t->sd->tmpl->name)) continue;
                TemplateDef* mt = nullptr;
                if (Type* nested = member_type(t, name, loc, mt)) {
                    t = nested;
                    continue;
                }
                return nullptr;
            }
            if (t->sd->nested_named(name)) {
                // For a compound type-id the outer type parser owns the
                // declarator. Only a bare alias denotes the declaration itself.
                Tok next = peek(k).kind;
                if (next == Tok::Star || next == Tok::Amp || next == Tok::AmpAmp || next == Tok::LBrack
                    || next == Tok::LParen || next == Tok::KwConst || next == Tok::KwVolatile)
                    return nullptr;
            }
            if (Expr* e = reflect_class_entity(t, name, loc)) {
                pos_ += k;
                return e;
            }
        }
        if (const auto* values = enum_scope(t))
            for (usize i = 0; i < values->size(); ++i)
                if ((*values)[i].first == name) {
                    pos_ += k;
                    return reflect_entity({MetaKind::Enumerator, t, i}, loc);
                }
        break;
    }
    return nullptr;
}

Expr* Parser::reflect_class_entity(Type* owner, u32 name, SrcLoc loc, Type* naming) {
    owner = Types::unqual(owner);
    if (!naming) naming = owner;
    StructDef* sd = owner->sd;
    if (contains(sd->using_members, name))
        fatal(loc, "'^^' cannot be applied to a using-declaration");
    Type* scope = cur_class_ ? cur_class_ : fn_ ? fn_->cls : nullptr;
    Type* object = scope && scope->sd && derives_from(scope->sd, naming->sd) ? scope : nullptr;
    for (usize i = 0; i < sd->fields.size(); ++i) {
        if (sd->fields[i].name != name) continue;
        check_member_access(naming, name, loc, object);
        return reflect_entity({MetaKind::Member, owner, i}, loc);
    }
    for (const auto& e : sd->enumerators) {
        if (e.sym != name) continue;
        check_member_access(naming, name, loc);
        if (const auto* values = enum_scope(e.ty))
            for (usize i = 0; i < values->size(); ++i)
                if ((*values)[i].first == name) return reflect_entity({MetaKind::Enumerator, e.ty, i}, loc);
    }
    for (auto& [sym, v] : sd->statics) {
        if (sym != name) continue;
        check_member_access(naming, name, loc);
        MetaEntity m{MetaKind::Variable, owner};
        m.variable = v;
        return reflect_entity(m, loc);
    }
    if (Type* nested = sd->nested_named(name)) {
        check_member_access(naming, name, loc);
        return reflect_entity(nested_entity(owner, name, nested), loc);
    }
    Func* found = nullptr;
    for (Func* f : sd->methods.all()) {
        if (f->method != name || f->is_ctor) continue;
        if (found && f != found) fatal(loc, "cannot reflect an unresolved overload set");
        found = f;
    }
    // Deleted declarations are kept outside the normal method table.
    // Include them in reflection lookup and in overload-set ambiguity.
    if (sd->complete && (name == S_dtor || name == S_assign
        || (sd->default_cmp == 2 && interner().name(name) == "operator==")))
        reflect_specials(owner);
    if (auto it = meta_members_.find(sd); it != meta_members_.end())
        for (const auto& m : it->second) {
            Func* f = m.kind == MetaKind::Function ? m.function : nullptr;
            if (!f || f->method != name || f->is_ctor || f->ineligible || f->req_unsat
                || (!meta_deleted_.contains(f) && !meta_implicit_.contains(f))) continue;
            if (found && f != found) fatal(loc, "cannot reflect an unresolved overload set");
            found = f;
        }
    if (found) {
        check_func_access(naming, found, loc, object);
        return reflect_entity(reflected_function(found), loc);
    }
    // A derived-name qualifier affects access checking but the reflection
    // denotes the original declaration in the base.
    Expr* inherited = nullptr;
    if (name != S_dtor) for (const BaseSpec& b : sd->bases) {
        if (!b.ty->is_class() || !b.ty->sd) continue;
        // A declaration in a more derived branch hides the lookup set of
        // a virtual base shared with that branch ([class.member.lookup]).
        if (b.is_virtual && any_of(sd->bases, [&](const BaseSpec& other) {
                if (&other == &b || !other.ty->is_class() || !other.ty->sd) return false;
                auto* derived = other.ty->sd;
                return derives_from(derived, b.ty->sd) && (own_access(derived, {name, nullptr, nullptr}) != 4
                       || !methods_named(derived, name).empty());
            })) continue;
        Expr* e = reflect_class_entity(b.ty, name, loc, naming);
        if (!e) continue;
        if (inherited && e->ival != inherited->ival) fatal(loc, "ambiguous reflected member");
        inherited = e;
    }
    return inherited;
}

Expr* Parser::reflected_member_pointer(MetaEntity m, SrcLoc loc) {
    if (m.kind == MetaKind::Member) {
        const Field& field = m.owner->sd->fields[m.index];
        if (field.bit_width || field.ty->kind == TypeKind::Ref)
            fatal(loc, "cannot form a pointer to a bit-field or reference member");
        u8 cv = (field.is_const ? Type::cv_const : 0) | (field.is_volatile ? Type::cv_volatile : 0);
        Type* t = cv ? Types::qual(field.ty, cv) : field.ty;
        return int_lit(field.offset + 1, member_ptr_type(m.owner, t), loc);
    }
    if (m.kind == MetaKind::Function && m.function->cls && (!m.function->is_static || m.function->xobj)) {
        Func* f = m.function;
        if (f->is_ctor || f->method == S_dtor || f->constexpr_kind == 3 || meta_implicit_.contains(f) || entity_deleted(f))
            fatal(loc, "cannot form a pointer to this member function");
        if (f->xobj) {
            // An explicit object parameter is part of the function type.
            // Taking its address yields an ordinary function pointer.
            deduce_ret_now(f);
            use(f);
            return func_address(f, loc);
        }
        return member_fn_pointer(f, m.owner, loc);
    }
    return nullptr;
}

Expr* Parser::entity_splice(const MetaEntity& m, Expr* object, SrcLoc loc) {
    if (m.kind != MetaKind::Variable && m.kind != MetaKind::StructuredBinding && m.kind != MetaKind::Function)
        return nullptr;
    if (object) object = splice_object(object, m.owner, loc);
    if (m.kind == MetaKind::Variable || m.kind == MetaKind::StructuredBinding) {
        if (m.function && m.function != fn_ && !m.variable->global)
            fatal(loc, "spliced automatic variable belongs to a different function");
        Expr* e = var_value(m.variable, loc);
        return object ? comma(object, e) : e;
    }
    Func* f = m.function;
    if (f->ns == meta_namespace_.value && meta_query_functions_.contains(f->name)) {
        if (object || !is(Tok::LParen)) fatal(loc, "a spliced reflection query requires a direct call");
        return reflection_builtin_call(interner().name(f->name), false, loc);
    }
    if (f->is_ctor || f->method == S_dtor || entity_deleted(f) || meta_implicit_.contains(f))
        fatal(loc, "this function cannot be spliced as an expression");
    bool instance = f->cls && (!f->is_static || f->xobj);
    if (instance && !object) fatal(loc, "member function splice requires an object");
    if (!is(Tok::LParen)) {
        if (instance) fatal(loc, "a member function splice requires a call");
        deduce_ret_now(f);
        named_fn(f);
        Expr* e = fn_ref(f, loc);
        return object ? comma(object, e) : e;
    }
    auto args = parse_args();
    if (instance) args.insert(args.begin(), object);
    // Do not perform ordinary name lookup again. A splice denotes exactly one
    // declaration, even when another overload would be a better match.
    Vec<Func*> candidates{f};
    pick_overload(candidates, args, loc, "spliced function", f->cls ? f->method : f->name, instance);
    if (f->is_virtual) return virtual_call(f, args, loc);
    Expr* value = call_func(f, std::move(args), loc, instance);
    return object && !instance ? comma(object, value) : value;
}

Type* Parser::entity_result(StringView name) const {
    if (name == "parameters_of") return meta_range_;
    if (name == "return_type_of" || name == "variable_of") return meta_info_;
    if (name == "is_namespace_alias" || name == "is_deleted" || name == "is_special_member_function" || name == "is_constructor"
        || name == "is_default_constructor" || name == "is_copy_constructor" || name == "is_move_constructor"
        || name == "is_destructor" || name == "is_assignment" || name == "is_copy_assignment"
        || name == "is_move_assignment" || name == "is_conversion_function" || name == "is_operator_function"
        || name == "is_literal_operator" || name == "is_variable" || name == "is_structured_binding"
        || name == "is_function" || name == "is_function_parameter"
        || name == "is_explicit_object_parameter" || name == "has_default_argument" || name == "is_vararg_function"
        || name == "is_class_member" || name == "is_namespace_member" || name == "is_static_member"
        || name == "is_public" || name == "is_protected" || name == "is_private" || name == "is_mutable_member"
        || name == "is_virtual" || name == "is_pure_virtual" || name == "is_override" || name == "is_final"
        || name == "is_explicit" || name == "is_noexcept" || name == "is_const" || name == "is_volatile"
        || name == "is_lvalue_reference_qualified" || name == "is_rvalue_reference_qualified"
        || name == "is_defaulted" || name == "is_user_declared" || name == "is_user_provided"
        || name == "is_complete_type" || name == "is_enumerable_type" || name == "has_default_member_initializer"
        || name == "has_static_storage_duration" || name == "has_thread_storage_duration"
        || name == "has_automatic_storage_duration" || name == "has_external_linkage"
        || name == "has_internal_linkage" || name == "has_module_linkage" || name == "has_c_language_linkage"
        || name == "has_linkage") return bool_type;
    return nullptr;
}

Expr* Parser::entity_query(StringView name, MetaEntity m, i64 access, SrcLoc loc) {
    if (Expr* e = member_query(name, m, access, loc)) return e;
    auto pred = [&](bool b) { return int_lit(b, bool_type, loc); };
    auto type_info = [&](Type* t) { return reflect_entity({MetaKind::Type, t}, loc); };
    bool param = m.kind == MetaKind::Parameter;
    Func* f = m.kind == MetaKind::Function ? m.function : nullptr;
    auto undeduced = [&](Type* result) {
        return result == auto_ret_ || result == auto_ref_ret_ || result == decltype_auto_ret_;
    };
    auto const_method = [](Func* fn) {
        if (fn->cls && fn->cls->sd && fn->cls->sd->is_closure && fn->method == S_operator_call)
            return !fn->xobj && !fn->mutable_lambda && !fn->static_lambda;
        return fn->const_method;
    };
    bool binding = m.kind == MetaKind::StructuredBinding;
    Var* v = m.kind == MetaKind::Variable || binding ? m.variable : nullptr;
    Type* t = m.kind == MetaKind::Type ? m.owner : nullptr;
    Type* ft = t && t->kind == TypeKind::Func ? t : nullptr;
    bool field = m.kind == MetaKind::Member;
    const Field* member = field ? &m.owner->sd->fields[m.index] : nullptr;
    if (name == "is_variable") return pred(v && !binding);
    if (name == "is_structured_binding") return pred(binding);
    if (name == "is_function") return pred(f);
    if (name == "is_function_parameter") return pred(param);
    if (name == "is_explicit_object_parameter") return pred(param && !m.index && m.function->xobj);
    if (name == "has_default_argument")
        return pred(param && m.index < m.function->defaults.size() && m.function->defaults[m.index]);
    if (name == "is_vararg_function") return pred(f ? f->ty->variadic : ft && ft->variadic);
    if (name == "parameters_of" || name == "return_type_of") {
        if (!f && !ft) return meta_failure(loc, "reflection does not represent a function or function type");
        if (name == "return_type_of" && f && (f->is_ctor || f->method == S_dtor))
            return meta_failure(loc, "constructors and destructors have no return type");
        if (f) ft = own_fn_type(f);
        if (name == "return_type_of" && undeduced(ft->base))
            return meta_failure(loc, "the function return type has not been deduced");
        if (name == "return_type_of") return type_info(ft->base);
        Vec<Expr*> elements;
        for (usize i = 0; i < ft->params.size(); ++i) {
            if (f) {
                MetaEntity p = m;
                p.kind = MetaKind::Parameter;
                p.index = i;
                elements.push_back(reflect_entity(p, loc));
            } else elements.push_back(type_info(ft->params[i]));
        }
        meta_ranges_.push_back(std::move(elements));
        return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
    }
    if (name == "variable_of") {
        if (!param || m.function != fn_) return meta_failure(loc, "expected a parameter of the enclosing function");
        Var* p = reflected_parameter(m.function, m.index);
        if (!p) fatal(loc, "parameter variable is unavailable");
        MetaEntity var{MetaKind::Variable, void_type};
        var.variable = p;
        var.function = m.function;
        return reflect_entity(var, loc);
    }
    if (f || v || param) {
        if (name == "has_parent") return pred(true);
        if (name == "parent_of") {
            if (param || (v && m.function)) return reflect_entity(reflected_function(m.function), loc);
            if (m.owner != void_type) return type_info(m.owner);
            return reflect_entity({MetaKind::Namespace, void_type, f ? f->ns : m.index}, loc);
        }
        if (name == "identifier_of" || name == "has_identifier") {
            Var* p = param ? reflected_parameter(m.function, m.index) : v;
            u32 sym = f ? (f->cls ? f->method : f->name) : p ? p->name : 0;
            if (param) {
                auto it = meta_parameter_names_.find(m.function);
                if (it != meta_parameter_names_.end() && m.index < it->second.size()) {
                    sym = it->second[m.index];
                    if (sym == ~u32{0}) sym = 0;
                }
            }
            if (v && m.function && v->global)
                if (auto it = meta_local_names_.find(v); it != meta_local_names_.end()) sym = it->second;
            StringView id = sym ? last_name(interner().name(sym)) : StringView{};
            if (f && sym) id = meta_function_name(sym);
            if (p && meta_pack_parameters_.contains(p)) id = {};
            // The structured binding's unnamed backing variable is a namespace
            // member, but its internal storage name is not a C++ identifier.
            if (v && !binding && id.starts_with("__sb.")) id = {};
            if (f && id.starts_with("operator\"\"")) id.remove_prefix(10);
            else if (f && (f->is_ctor || f->method == S_dtor || (id.starts_with("operator") && id.size() > 8
                && !std::isalnum(u8(id[8])) && id[8] != '_'))) id = {};
            if (name == "has_identifier") return pred(!id.empty());
            if (id.empty()) return meta_failure(loc, "this reflection has no identifier");
            return str_literal(String(id), loc);
        }
        if (name == "type_of") {
            if (binding) return meta_failure(loc, "a structured binding does not have a reflected type");
            if (param) {
                Type* p = m.function->ty->params[m.function->hidden + m.index];
                return type_info(p->kind == TypeKind::Ref && p->copy_in ? p->base : Types::unqual(p));
            }
            if (f) {
                if (f->is_ctor || f->method == S_dtor) return meta_failure(loc, "this function has no type");
                Type* sig = own_fn_type(f);
                if (undeduced(sig->base)) return meta_failure(loc, "the function return type has not been deduced");
                sig->nx = entity_noexcept(f);
                sig->fn_const = const_method(f);
                sig->fn_vol = f->vol_method;
                sig->mref = f->ref_qual;
                return type_info(sig);
            }
            Type* ty = v->ty;
            // A by-value class parameter uses an internal reference for ABI
            // lowering. Reflection observes the declared variable type.
            if (ty->kind == TypeKind::Ref && ty->copy_in) ty = ty->base;
            if (ty->kind != TypeKind::Ref) {
                if (v->is_const || (v->cv & Var::obj_const)) ty = Types::qual(ty, Type::cv_const);
                if (v->cv & Var::obj_vol) ty = Types::qual(ty, Type::cv_volatile);
            }
            return type_info(ty);
        }
        if (name == "size_of" || name == "alignment_of" || name == "bit_size_of") {
            if (!v || binding || (v->ty->kind == TypeKind::Ref && !v->ty->copy_in))
                return meta_failure(loc, "'{}' requires an object", name);
            Type* ty = unref(v->ty);
            // An array of unknown bound may still declare an aligned object.
            if (!ty->size && !(name == "alignment_of" && ty->kind == TypeKind::Array && ty->base->size))
                return meta_failure(loc, "'{}' requires a complete object", name);
            return int_lit(name == "alignment_of" ? max<u32>(ty->align, v->align)
                          : name == "bit_size_of" ? ty->size * 8 : ty->size, ulong_type, loc);
        }
    }
    if (binding) v = nullptr;
    if (m.kind == MetaKind::Object) {
        if (name == "is_const") return pred((m.owner->cv | m.owner->elem()->cv) & Type::cv_const);
        if (name == "is_volatile") return pred((m.owner->cv | m.owner->elem()->cv) & Type::cv_volatile);
        if (name == "has_static_storage_duration") return pred(m.variable->global && !m.variable->tls);
    }
    if (name == "is_const")
        return pred(f ? const_method(f) : ft ? ft->fn_const : v ? v->is_const || (v->cv & Var::obj_const)
                    : member ? member->is_const || (member->ty->elem()->cv & Type::cv_const)
                    : t && ((t->cv | t->elem()->cv) & Type::cv_const));
    if (name == "is_volatile")
        return pred(f ? f->vol_method : ft ? ft->fn_vol : v ? v->cv & Var::obj_vol
                    : member ? member->is_volatile || (member->ty->elem()->cv & Type::cv_volatile)
                    : t && ((t->cv | t->elem()->cv) & Type::cv_volatile));
    if (name == "is_mutable_member") return pred(member && member->is_mutable);
    if (name == "has_default_member_initializer") return pred(member && (member->init || member->init_pos));
    if (name == "is_virtual") return pred(f ? f->is_virtual : m.kind == MetaKind::Base && m.owner->sd->bases[m.index].is_virtual);
    if (name == "is_pure_virtual") return pred(f && f->is_pure);
    if (name == "is_override") return pred(f && f->cls && f->is_virtual && overrides_virtual(f, f->cls->sd));
    if (name == "is_final") return pred(f ? f->is_final : t && t->is_struct() && t->sd && t->sd->is_final);
    if (name == "is_explicit") return pred(f && f->is_explicit);
    if (name == "is_deleted") return pred(f && entity_deleted(f));
    if (name == "is_constructor") return pred(f && f->is_ctor);
    if (name == "is_default_constructor") return pred(f && f->is_ctor && f->defaults_from(0));
    if (name == "is_destructor") return pred(f && f->method == S_dtor);
    if (name == "is_assignment") return pred(f && f->method == S_assign);
    if (name == "is_copy_constructor" || name == "is_move_constructor" || name == "is_copy_assignment"
        || name == "is_move_assignment" || name == "is_special_member_function") {
        if (!f || !f->cls) return pred(false);
        SpecialMember k = special_member_kind(f->cls->sd, f);
        if (name == "is_copy_constructor") return pred(k == SpecialMember::CopyCtor);
        if (name == "is_move_constructor") return pred(k == SpecialMember::MoveCtor);
        if (name == "is_copy_assignment") return pred(k == SpecialMember::CopyAssign);
        if (name == "is_move_assignment") return pred(k == SpecialMember::MoveAssign);
        return pred(k != SpecialMember::None || f->method == S_dtor || (f->is_ctor && f->defaults_from(0)));
    }
    if (name == "is_conversion_function" || name == "is_operator_function" || name == "is_literal_operator") {
        if (!f) return pred(false);
        StringView n = meta_function_name(f->cls ? f->method : f->name);
        bool op = n.starts_with("operator") && n.size() > 8 && !std::isalnum(u8(n[8])) && n[8] != '_';
        bool literal = op && (n.starts_with("operator \"") || n.starts_with("operator\""));
        bool conversion = op && n[8] == ' ' && !literal && !n.starts_with("operator new")
            && !n.starts_with("operator delete") && !n.starts_with("operator co_await");
        return pred(name == "is_conversion_function" ? conversion
                    : name == "is_literal_operator" ? literal : op && !conversion && !literal);
    }
    if (name == "is_defaulted") return pred(f && (f->defaulted || (f->implicit && f->method == S_dtor)));
    if (name == "is_user_declared") return pred(f && !f->implicit);
    if (name == "is_user_provided") return pred(f && !f->implicit && !f->defaulted && !entity_deleted(f));
    if (name == "is_noexcept") {
        return pred(f ? entity_noexcept(f) : ft && ft->nx);
    }
    if (name == "is_lvalue_reference_qualified" || name == "is_rvalue_reference_qualified")
        return pred((f ? f->ref_qual : ft ? ft->mref : 0) == (name == "is_lvalue_reference_qualified" ? 1 : 2));
    if (name == "has_automatic_storage_duration") return pred(v && !v->global);
    if (name == "has_static_storage_duration") return pred(v && v->global && !v->tls);
    if (name == "has_thread_storage_duration") return pred(v && v->tls);
    if (name == "is_complete_type" || name == "is_enumerable_type") {
        if (!t) return pred(false);
        t = Types::unqual(t);
        complete_grown(t);
        if (name == "is_enumerable_type" && t == meta_info_) return pred(false);
        if (name == "is_enumerable_type")
            return pred(t->is_struct() ? t->sd && t->sd->complete : t->is_enum && t != enum_open_ && enum_scope(t));
        if (t == enum_open_) return pred(enum_is(t, &EnumDef::fixed));
        return pred(t->kind != TypeKind::Void && (t->is_struct() ? t->sd && t->sd->complete
                    : t->kind == TypeKind::Array ? t->count >= 0 && t->base->size : true));
    }
    return nullptr;
}

}
}
