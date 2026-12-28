// MIT License, see LICENSE

#include "front/parser_impl.h"

namespace Ftl {
namespace {

Parser::MetaEntity Parser::namespace_alias(u32 sym, u32 ns, usize target) {
    if (meta_std_scope_ && target == meta_std_scope_) target = usize(qual_std);
    usize i = 0;
    for (; i < meta_namespace_aliases_.size(); ++i)
        if (meta_namespace_aliases_[i].first == sym && meta_namespace_aliases_[i].second == ns) break;
    if (i == meta_namespace_aliases_.size()) meta_namespace_aliases_.push_back({sym, ns});
    return {MetaKind::Namespace, void_type, target, nullptr, i64(i + 1)};
}

void Parser::declare_namespace_alias(u32 sym, int target, SrcLoc loc, bool block) {
    void* declaration = nullptr;
    if (lex_options.reflection && !in_runtime()) {
        // The standard namespace uses a negative qualifier. Give its aliases
        // a valid lookup slot while retaining the canonical reflection ID.
        if (target == qual_std) {
            if (!meta_std_scope_) {
                meta_std_scope_ = u32(nss_.size());
                nss_.push_back({S_std, 0, false, true, {}});
            }
            target = int(meta_std_scope_);
        }
        const Entry* old = block ? lookup(sym) : lookup_in(cur_ns_, sym, false);
        if (old && !old->rt && old->depth == depth() && old->ns == cur_ns_) {
            if (old->kind != EntryKind::Namespace || old->value != target)
                fatal(loc, "namespace alias '{}' conflicts with a previous declaration", interner().name(sym));
            return;
        }
        if (block) {
            // Reusing an alias name in a different block declares a new
            // entity, even if both aliases denote the same namespace.
            meta_namespace_aliases_.push_back({sym, u32(qual_none)});
            usize id = meta_namespace_aliases_.size();
            usize ns = meta_std_scope_ && u32(target) == meta_std_scope_ ? usize(qual_std) : usize(target);
            MetaEntity m{MetaKind::Namespace, void_type, ns, nullptr, i64(id)};
            m.function = fn_;
            meta_ns_alias_sites_[id] = loc;
            declaration = arena().make<u8>();
            meta_local_namespaces_.emplace(declaration, m);
        } else {
            auto m = namespace_alias(sym, cur_ns_, usize(target));
            meta_ns_alias_sites_[usize(m.value)] = loc;
        }
    }
    if (!block) declaration = arena().make<u8>();
    declare(sym, EntryKind::Namespace, declaration, target, loc);
}

void Parser::note_reflected_declaration(u32 sym, EntryKind kind, void* p, i64 value, SrcLoc loc) {
    MetaEntity m{MetaKind::Namespace, void_type};
    if (kind == EntryKind::Namespace) {
        if (value < 0) return;
        if (p) m = namespace_alias(sym, cur_ns_, usize(value));
        else m.index = usize(value);
    } else if (!p) return;
    else if (kind == EntryKind::Type) {
        m.kind = MetaKind::Type;
        m.owner = static_cast<Type*>(p);
        if (value < 0 && value >= -i64(meta_aliases_.size())) m.index = usize(-value);
    } else if (kind == EntryKind::Var) {
        m.kind = MetaKind::Variable;
        m.variable = static_cast<Var*>(p);
        m.index = cur_ns_;
        if (decl_internal_) meta_internal_.insert(m.variable);
        if (user_extern_c_) meta_c_linkage_.insert(m.variable);
        meta_object_scopes_.try_emplace(m.variable, nullptr);
    } else if (kind == EntryKind::Func) {
        m = reflected_function(static_cast<Func*>(p));
    } else if (kind == EntryKind::Template) {
        m.kind = MetaKind::Template;
        m.tmpl = static_cast<TemplateDef*>(p);
    } else return;
    // The first declaration fixes attachment. In particular, an export in
    // an interface applies to a later definition in its implementation, and
    // linkage specifications attach to the global module even after import.
    if (p && loc.line && parse_setup.native_module_unexported && kind != EntryKind::Namespace
        && !(kind == EntryKind::Type && value < 0))
        meta_module_linkage_.try_emplace(p, !native_module_at(loc).empty() && parse_setup.native_module_unexported(loc));
    meta_namespaces_[cur_ns_].push_back(m);
}

Expr* Parser::namespace_members(u32 ns, SrcLoc loc) {
    Vec<Expr*> elements;
    UnorderedSet<i64> seen;
    for (const MetaEntity& m : meta_namespaces_[ns]) {
        if (m.kind == MetaKind::Type && !m.index) {
            if (m.owner->is_struct() && m.owner->sd) {
                StructDef* sd = m.owner->sd;
                if (sd->tmpl || sd->is_closure || sd->outer || sd->ns != ns) continue;
            } else if (!m.owner->is_enum) continue;
        }
        if (m.function && (m.function->cls || m.function->tmpl_inst || m.function->ns != ns
                           || m.function->ineligible || m.function->req_unsat || m.function->hidden_in)) continue;
        if (m.variable && (!m.variable->global || m.variable->nttp || meta_bindings_.contains(m.variable))) continue;
        if (m.tmpl && (m.tmpl->owner || m.tmpl->ns != ns)) continue;
        Expr* id = reflect_entity(m, loc);
        if (seen.insert(id->ival).second) elements.push_back(id);
    }
    meta_ranges_.push_back(std::move(elements));
    return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
}

Expr* Parser::splice_object(Expr* object, Type* cls, SrcLoc loc) {
    Type* obj = Types::unqual(object->ty);
    if (same_type(obj, cls)) return object;
    u32 offset = 0;
    if (!cls->is_struct() || !obj->is_struct() || !is_base_of(cls, obj, &offset)
        || base_subobjects(cls, obj) != 1 || !check_base_access(cls, obj, loc))
        fatal(loc, "splice does not denote an unambiguous accessible member of this object");
    if (const VBase* vb = vbase_path(cls, obj, &offset)) object = vbase_lvalue(object, *vb);
    return member(object, offset, Types::qual(cls, object->ty->cv));
}

Parser::MetaEntity Parser::nested_entity(Type* cls, u32 sym, Type* nested) {
    MetaEntity m{MetaKind::Type, nested};
    if (nested->is_struct() && nested->sd && nested->sd->outer == cls
        && last_name(interner().name(nested->sd->name)) == interner().name(sym)) return m;
    if (const auto* d = enum_def(nested); d && d->cls == cls && last_name(d->key) == interner().name(sym)) return m;
    // Aliasing a member type does not make the alias's parent the parent of
    // its underlying type. Keep that relationship on the declaration.
    for (const auto& [id, owner] : meta_alias_owners_) {
        if (owner != cls || meta_aliases_[id - 1].first != sym) continue;
        m.index = id;
        return m;
    }
    meta_aliases_.push_back({sym, cls->sd->ns});
    m.index = meta_aliases_.size();
    meta_alias_owners_[m.index] = cls;
    return m;
}

Type* Parser::entity_class(MetaEntity m) {
    if (m.kind == MetaKind::Member || m.kind == MetaKind::Base || m.kind == MetaKind::UnnamedBitField) return m.owner;
    if (m.kind == MetaKind::Variable || m.kind == MetaKind::Function)
        return m.owner == void_type ? nullptr : m.owner;
    if (m.kind == MetaKind::Template) return m.tmpl->owner;
    if (m.kind != MetaKind::Type) return nullptr;
    if (m.index) {
        auto it = meta_alias_owners_.find(m.index);
        return it == meta_alias_owners_.end() ? nullptr : it->second;
    }
    if (m.owner->is_struct() && m.owner->sd) return m.owner->sd->outer;
    if (const auto* d = enum_def(Types::unqual(m.owner))) return d->cls;
    return nullptr;
}

Expr* Parser::make_access_context(SrcLoc loc) {
    MetaPoint p = reflection_point();
    MetaContext ctx;
    {
        Override caller(cur_class_, p.cls), body(body_class_, p.body), fr(friend_class_, p.fr);
        Override own(default_arg_fn_, static_cast<Func*>(nullptr));
        access_classes(p.fn, ctx.classes);
    }
    ctx.scope = reflection_scope(p.fn || p.implicit ? "current_function" : p.cls ? "current_class" : "current_namespace", loc)->ival;
    meta_contexts_.push_back(std::move(ctx));
    return int_lit(i64(meta_contexts_.size() + 2), meta_access_, loc);
}

Expr* Parser::reflection_access(Expr* e) {
    SrcLoc loc = next().loc();
    StringView name = interner().name(expect(Tok::Ident).sym);
    expect(Tok::LParen);
    Expr* via = nullptr;
    if (name == "via") {
        via = assignment();
        if (Types::unqual(via->ty) != meta_info_) fatal(loc, "expected std::meta::info");
    } else if (name != "scope" && name != "designating_class") fatal(loc, "unknown access context member '{}'", name);
    expect(Tok::RParen);
    return reflection_query(name, e, via, via ? meta_access_ : meta_info_, loc);
}

Expr* Parser::evaluate_access_query(StringView name, i64 context, i64 via, SrcLoc loc) {
    if (context < 1 || u64(context) > meta_contexts_.size() + 2)
        fatal(loc, "expected a constant std::meta::access_context");
    MetaContext ctx;
    if (context == 2) ctx.scope = reflect_entity({MetaKind::Namespace, void_type, 0}, loc)->ival;
    if (context > 2) ctx = meta_contexts_[context - 3];
    if (name == "scope") return int_lit(ctx.scope, meta_info_, loc);
    if (name == "designating_class") return int_lit(ctx.designator, meta_info_, loc);
    if (via) {
        if (via < 0 || u64(via) > meta_entities_.size()) fatal(loc, "invalid designating class");
        MetaEntity item = meta_entities_[usize(via - 1)];
        Type* c = item.owner;
        if (item.kind != MetaKind::Type || !c->is_struct() || !c->sd || c->sd->is_union)
            return meta_failure(loc, "expected a class as the designating type");
        complete_grown(c);
        if (!c->sd->complete) return meta_failure(loc, "incomplete designating class");
    }
    ctx.designator = via;
    meta_contexts_.push_back(std::move(ctx));
    return int_lit(i64(meta_contexts_.size() + 2), meta_access_, loc);
}

u8 Parser::entity_access(MetaEntity m, i64 context, bool* accessible) {
    if (accessible) *accessible = true;
    if (m.kind == MetaKind::Type && !m.index && m.owner->is_struct() && m.owner->sd && m.owner->sd->outer) {
        StructDef* sd = m.owner->sd;
        TemplateDef* td = sd->spec_of ? sd->spec_of : sd->tmpl;
        if (td && td->owner) return entity_access({MetaKind::Template, void_type, 0, td}, context, accessible);
    }
    Type* cls = entity_class(m);
    if (!cls || !cls->is_struct() || !cls->sd) return 4;
    StructDef* sd = cls->sd;
    const MetaContext* ctx = context > 2 ? &meta_contexts_[context - 3] : nullptr;
    bool checked = context == 2 || (ctx && ctx->scope);
    StructDef* via = ctx && ctx->designator ? meta_entities_[usize(ctx->designator - 1)].owner->sd : sd;
    if (accessible && via != sd && !derives_from(via, sd)) {
        *accessible = false;
        return 4;
    }
    if (m.kind == MetaKind::Base) {
        auto& b = sd->bases[m.index];
        if (accessible && checked)
            *accessible = ctx && !ctx->classes.empty() ? base_accessible(via, b.ty->sd, ctx->classes)
                : member_access(via, {0, nullptr, b.ty->sd}) == 0;
        return b.access;
    }
    AccessQuery q{0, nullptr, nullptr};
    Func synthetic;
    if (m.kind == MetaKind::UnnamedBitField || m.kind == MetaKind::Template) {
        // No spelling is available for an unnamed bit-field. A declaration
        // with an explicit access specifier takes the same path as a method.
        synthetic.cls = cls;
        synthetic.access = m.kind == MetaKind::Template ? m.tmpl->access : meta_unnamed_[m.index].access;
        q.f = &synthetic;
    }
    if (m.kind == MetaKind::Member) q.name = sd->fields[m.index].name;
    if (m.kind == MetaKind::Function) q.name = m.function->method, q.f = m.function;
    if (m.kind == MetaKind::Variable)
        for (auto& [n, v] : sd->statics) if (v == m.variable) q.name = n;
    if (m.kind == MetaKind::Type) {
        if (m.index) q.name = meta_aliases_[m.index - 1].first;
        else for (auto& [n, t] : sd->nested) if (t == m.owner) { q.name = n; break; }
    }
    if (m.kind == MetaKind::Template) q.name = m.tmpl->name;
    u8 access = own_access(sd, q);
    if (accessible && checked) {
        bool instance = m.kind == MetaKind::Member || (q.f && !q.f->is_static);
        *accessible = ctx && !ctx->classes.empty() ? accessible_in(via, q, via, instance, ctx->classes)
            : member_access(via, q) == 0;
    }
    return access;
}

// A closure's call operator is an eligible member. Captures and compiler
// generated conversion helpers are implementation details of the closure.
TemplateDef* Parser::reflect_closure(Type* cls, SrcLoc loc) {
    StructDef* sd = cls->sd;
    if (auto it = meta_members_.find(sd); it != meta_members_.end()) {
        for (const auto& m : it->second) if (m.kind == MetaKind::Template) return m.tmpl;
        return nullptr;
    }
    if (auto it = generic_lambdas_.find(sd); it != generic_lambdas_.end()) {
        GenericLambda* g = it->second;
        TemplateDef* sig = g->tmpl ? g->tmpl : lambda_sig_of(g);
        if (!sig) fatal(loc, "the generic lambda's call signature is unavailable");
        // A deduction signature can be shared with lambda instantiation.
        // Do not overwrite its internal name or its constructor marker.
        auto* td = arena().make<TemplateDef>();
        td->params = sig->params;
        td->pattern = sig->pattern;
        td->lambda_sig = true;
        td->ns = g->ns;
        td->name = S_operator_call;
        td->is_static = g->is_static;
        td->pos = g->param_pos;
        td->body_pos = g->body_pos;
        td->owner = cls;
        meta_members_[sd].push_back({MetaKind::Template, void_type, 0, td});
        return td;
    }
    for (Func* f : methods_named(sd, S_operator_call))
        meta_members_[sd].push_back(reflected_function(f));
    return nullptr;
}

// FTLC normally emits only special members that are odr-used. Reflection
// needs their declarations even before any use, without attaching bodies or
// inserting the declarations into overload resolution or the code generator.
void Parser::reflect_specials(Type* cls) {
    StructDef* sd = cls->sd;
    if (!meta_specials_.insert(sd).second || sd->is_closure) return;
    bool ctor = false, dtor = false, copy = false, assign = false, moved = false;
    for (const auto& m : meta_members_[sd]) {
        if (m.kind == MetaKind::Template) ctor |= m.tmpl->is_ctor;
        if (m.kind != MetaKind::Function) continue;
        Func* f = m.function;
        if (f->implicit) continue;
        ctor |= f->is_ctor;
        dtor |= f->method == S_dtor;
        SpecialMember k = special_member_kind(sd, f);
        copy |= k == SpecialMember::CopyCtor;
        assign |= k == SpecialMember::CopyAssign;
        moved |= k == SpecialMember::MoveCtor || k == SpecialMember::MoveAssign;
    }
    auto add = [&](u32 method, bool has_source, bool move = false) {
        // A virtual special member may already exist for vtable emission.
        // Preserve its identity for direct lookup and members_of alike.
        if (method == S_dtor || method == S_assign)
            for (Func* f : methods_named(sd, method)) {
                if (!f->implicit) continue;
                if (method == S_assign && (special_member_kind(sd, f) == SpecialMember::MoveAssign) != move)
                    continue;
                meta_members_[sd].push_back(reflected_function(f));
                return;
            }
        Func* f = arena().make<Func>();
        f->cls = cls;
        f->ns = sd->ns;
        f->name = f->method = method;
        f->is_ctor = method == sd->name;
        f->hidden = 1;
        f->implicit = f->defaulted = true;
        f->default_assign = method == S_assign;
        Vec<Type*> params{ptr(cls)};
        if (has_source) {
            bool cv = !move && implicit_copy_takes_const(cls, f->default_assign);
            Type* source = Types::ref(cv ? Types::qual(cls, Type::cv_const) : cls);
            source->rref = move;
            params.push_back(source);
            if (!move && moved) meta_deleted_.insert(f);
        }
        if (method == S_dtor) {
            for (const BaseSpec& base : sd->bases)
                for (Func* vf : base.ty->sd->vtable) f->is_virtual |= vf->method == S_dtor;
        }
        f->ty = func(f->default_assign ? Types::ref(cls) : void_type, std::move(params), false);
        meta_implicit_.insert(f);
        meta_members_[sd].push_back(reflected_function(f));
    };
    if (!ctor) add(sd->name, false);
    if (!copy) add(sd->name, true);
    if (!assign) add(S_assign, true);
    if (!copy && !assign && !moved && !dtor && has_implicit_move_ctor(sd)) {
        add(sd->name, true, true);
        add(S_assign, true, true);
    }
    if (!dtor) add(S_dtor, false);
    // [class.compare.default] An in-class defaulted spaceship also declares
    // an equality operator unless an equality operator was declared. Keep
    // this declaration separate from the overload machinery, which already
    // synthesizes equality calls when needed.
    if (sd->default_cmp != 2 || sd->default_eq || sd->no_implicit_eq) return;
    u32 eq = interner().intern("operator==");
    if (!methods_named(sd, eq).empty() || !member_templates_named(sd, eq).empty()
        || contains(befrienders_[eq], sd)) return;
    for (const auto& member : meta_members_[sd])
        if (member.kind == MetaKind::Function && member.function->method == eq) return;
    for (Func* cmp : methods_named(sd, interner().intern("operator<=>"))) {
        if (cmp->default_cmp_fn != 2) continue;
        Func* f = arena().make<Func>(*cmp);
        f->name = f->method = eq;
        f->ty = arena().make<Type>(*cmp->ty);
        f->ty->base = bool_type;
        f->ty->ptr_cache = f->ty->unq = f->ty->quals = nullptr;
        f->default_cmp_fn = 1;
        f->default_cmp_ok = 0;
        f->implicit = true;
        f->body = nullptr;
        meta_implicit_.insert(f);
        meta_members_[sd].push_back(reflected_function(f));
    }
}

bool Parser::entity_deleted(Func* f) {
    if (deleted_specs_.contains(f) || meta_deleted_.contains(f)) return true;
    if (!f->defaulted || !f->cls) return false;
    if (f->default_cmp_fn) return defaulted_cmp_deleted(f, f->loc);
    if (f->method == S_dtor) return f->cls->sd->dtor_hidden && !f->access;
    SpecialMember k = special_member_kind(f->cls->sd, f);
    if (k != SpecialMember::None)
        return implicit_special_deleted(f->cls->sd, f->is_ctor,
                                        k == SpecialMember::MoveCtor || k == SpecialMember::MoveAssign);
    return f->is_ctor && implicit_default_ctor_deleted(f->cls);
}

bool Parser::entity_noexcept(Func* f) {
    settle_nx(f);
    if (f->default_cmp_fn && !f->noexcept_false) defaulted_cmp_deleted(f, f->loc);
    if (!f->defaulted || !f->cls || f->noexcept_false || f->is_noexcept) return f->is_noexcept;
    SpecialMember k = special_member_kind(f->cls->sd, f);
    if (f->is_ctor)
        return nothrow_special(f->cls, k == SpecialMember::CopyCtor ? 1 : k == SpecialMember::MoveCtor ? 2 : 0, true);
    if (f->method == S_assign) return nothrow_assign(f->cls, k == SpecialMember::MoveAssign);
    return f->method == S_dtor && !dtor_may_throw(f->cls, false);
}

Expr* Parser::member_query(StringView name, MetaEntity m, i64 access, SrcLoc loc) {
    auto pred = [&](bool v) { return int_lit(v, bool_type, loc); };
    if (m.kind == MetaKind::Object && (name == "is_namespace_member" || name == "is_class_member"
        || name == "is_static_member" || name == "is_public" || name == "is_protected" || name == "is_private"
        || name == "is_accessible")) {
        auto it = meta_object_scopes_.find(m.variable);
        if (name == "is_namespace_member") return pred(it != meta_object_scopes_.end() && !it->second);
        if (it == meta_object_scopes_.end() || !it->second) return pred(name == "is_accessible");
        MetaEntity member{MetaKind::Variable, it->second};
        member.variable = m.variable;
        return member_query(name, member, access, loc);
    }
    // An unscoped enumerator belongs to its enclosing class or namespace.
    // Its reflected parent, however, is always the enumeration itself.
    if (m.kind == MetaKind::Enumerator && !scoped_enum(m.owner)
        && (name == "is_class_member" || name == "is_namespace_member" || name == "is_accessible"
            || name == "is_public" || name == "is_protected" || name == "is_private"))
        return member_query(name, {MetaKind::Type, m.owner}, access, loc);
    if (name == "has_parent" || name == "parent_of") {
        bool c = (m.kind == MetaKind::Function && m.function->extern_c)
            || (m.kind == MetaKind::Variable && meta_c_linkage_.contains(m.variable));
        if (c && name == "parent_of") return meta_failure(loc, "a declaration with C language linkage has no reflected parent");
        if (c) return pred(false);
    }
    if (name == "is_namespace_alias") return pred(m.kind == MetaKind::Namespace && m.value);
    if (m.kind == MetaKind::Type && (name == "is_namespace_member" || name == "parent_of")) {
        Func* enclosing = nullptr;
        if (m.index) {
            if (auto it = meta_local_aliases_.find(m.index); it != meta_local_aliases_.end()) enclosing = it->second;
        } else if (m.owner->is_struct() && m.owner->sd && !m.owner->sd->outer)
            enclosing = m.owner->sd->local_fn;
        else if (const auto* d = enum_def(Types::unqual(m.owner))) enclosing = d->local_fn;
        if (enclosing) return name == "is_namespace_member" ? pred(false) : reflect_entity(reflected_function(enclosing), loc);
    }
    if (m.kind == MetaKind::Namespace && m.value) {
        auto [sym, ns] = meta_namespace_aliases_[usize(m.value - 1)];
        if (name == "identifier_of") return str_literal(String(interner().name(sym)), loc);
        if (name == "has_identifier") return pred(true);
        if (m.function && name == "parent_of") return reflect_entity(reflected_function(m.function), loc);
        if (name == "parent_of") return reflect_entity({MetaKind::Namespace, void_type, ns}, loc);
        if (name == "dealias") return reflect_entity({MetaKind::Namespace, void_type, m.index}, loc);
    }
    if (m.kind == MetaKind::UnnamedBitField) {
        MetaBitField field = meta_unnamed_[m.index];
        if (name == "is_bit_field" || name == "has_parent") return pred(true);
        if (name == "has_identifier") return pred(false);
        if (name == "identifier_of") return meta_failure(loc, "unnamed bit-field has no identifier");
        if (name == "type_of") return reflect_entity({MetaKind::Type, field.type}, loc);
        if (name == "parent_of") return reflect_entity({MetaKind::Type, m.owner}, loc);
        if (name == "offset_of") return int_lit(i64(field.bit), long_type, loc);
        if (name == "bit_size_of") return int_lit(field.width, ulong_type, loc);
        if (name == "size_of" || name == "alignment_of") return meta_failure(loc, "bit-field has no byte size or alignment");
    }
    if (name == "has_linkage" || name == "has_internal_linkage" || name == "has_external_linkage"
        || name == "has_c_language_linkage" || name == "has_module_linkage") {
        bool linked = false, internal = false, c = false;
        usize ns = 0;
        Type* cls = entity_class(m);
        if (m.kind == MetaKind::Variable && !m.function) {
            linked = true;
            ns = m.index;
            internal = meta_internal_.contains(m.variable);
            c = !cls && meta_c_linkage_.contains(m.variable);
        } else if (m.kind == MetaKind::Function) {
            linked = true;
            ns = m.function->ns;
            internal = m.function->attrs & FnAttr::Internal;
            c = m.function->extern_c;
        } else if (m.kind == MetaKind::Type && !m.index) {
            if (m.owner->is_struct() && m.owner->sd) cls = Types::unqual(m.owner);
            else if (const auto* d = enum_def(Types::unqual(m.owner))) {
                Type* t = Types::unqual(m.owner);
                auto site = meta_type_sites_.find(t);
                linked = t != meta_info_ && !d->local && (!d->anon || !d->scope.empty()
                    || (site != meta_type_sites_.end() && site->second.linkage_name));
                ns = d->ns;
            }
        } else if (m.kind == MetaKind::Template) linked = !m.tmpl->is_alias, ns = m.tmpl->ns;
        else if (m.kind == MetaKind::Namespace) {
            linked = !m.function;
            ns = m.value ? meta_namespace_aliases_[usize(m.value - 1)].second : m.index;
        }
        if (cls && m.kind != MetaKind::Member && m.kind != MetaKind::Base && m.kind != MetaKind::UnnamedBitField
            && !(m.kind == MetaKind::Type && m.index)) {
            linked = !cls->sd->local_class && !cls->sd->is_closure;
            ns = cls->sd->ns;
        }
        while (ns && ns < nss_.size()) {
            if (!nss_[ns].sym) internal = true;
            ns = nss_[ns].parent;
        }
        if (name == "has_c_language_linkage") return pred(c);
        if (name == "has_linkage") return pred(linked);
        if (name == "has_internal_linkage") return pred(linked && internal);
        bool module = false;
        if (linked && !internal && !c && m.kind != MetaKind::Namespace && parse_setup.native_module_unexported) {
            // [basic.link] Members inherit the linkage of their enclosing
            // class, including a definition provided in another module unit.
            while (cls && cls->sd->outer) cls = cls->sd->outer;
            const void* key = cls;
            if (cls && cls->sd->tmpl) key = cls->sd->tmpl;
            if (!key && m.kind == MetaKind::Type) key = Types::unqual(m.owner);
            if (!key && m.kind == MetaKind::Function) key = m.function;
            if (!key && m.kind == MetaKind::Variable) key = m.variable;
            if (!key && m.kind == MetaKind::Template) key = m.tmpl;
            if (auto it = meta_module_linkage_.find(key); it != meta_module_linkage_.end()) module = it->second;
        }
        return pred(linked && !internal && module == (name == "has_module_linkage"));
    }
    if (name == "is_class_member") return pred(m.kind != MetaKind::Base && entity_class(m));
    if (name == "is_namespace_member") {
        if (entity_class(m)) return pred(false);
        if (m.kind == MetaKind::Type && !m.index && m.owner->is_struct() && m.owner->sd
            && m.owner->sd->local_class) return pred(false);
        return pred(m.kind == MetaKind::Type || m.kind == MetaKind::Function
                    || (m.kind == MetaKind::Variable && !m.function)
                    || (m.kind == MetaKind::Namespace && m.index && !m.function) || m.kind == MetaKind::Template);
    }
    if (name == "is_static_member") return pred(entity_class(m) && (m.kind == MetaKind::Variable
        || (m.kind == MetaKind::Function && (m.function->is_static || m.function->static_lambda) && !m.function->xobj)
        || (m.kind == MetaKind::Template && (m.tmpl->is_var || (m.tmpl->is_static && !m.tmpl->xobj)))));
    if (name == "is_public" || name == "is_protected" || name == "is_private")
        return pred(entity_access(m, 0) == (name == "is_public" ? 0 : name == "is_protected" ? 1 : 2));
    if (name == "parent_of" && (m.kind == MetaKind::Template || (m.kind == MetaKind::Type && m.index)))
        if (Type* cls = entity_class(m)) return reflect_entity({MetaKind::Type, cls}, loc);
    bool has_fields = name == "has_inaccessible_nonstatic_data_members";
    bool has_bases = name == "has_inaccessible_bases";
    bool has_parts = name == "has_inaccessible_subobjects";
    bool parts = name == "subobjects_of";
    bool all = name == "members_of";
    if (!all && !parts && !has_fields && !has_bases && !has_parts
        && name != "static_data_members_of" && name != "is_accessible") return nullptr;
    if (access < 1 || u64(access) > meta_contexts_.size() + 2)
        fatal(loc, "expected a constant std::meta::access_context");
    auto visible = [&](MetaEntity item) {
        bool allowed;
        entity_access(item, access, &allowed);
        return allowed;
    };
    if (name == "is_accessible") return pred(visible(m));
    if (all && m.kind == MetaKind::Namespace) {
        if (m.index == usize(qual_std) || (meta_sym_ && m.index == usize(meta_namespace_.value)))
            fatal(loc, "standard namespace declarations are unavailable");
        return namespace_members(u32(m.index), loc);
    }
    Type* cls = Types::unqual(m.owner);
    if (m.kind != MetaKind::Type || !cls->is_struct()) return meta_failure(loc, "'{}' requires a class", name);
    complete_grown(cls);
    StructDef* sd = cls->sd;
    if (!sd || !sd->complete) return meta_failure(loc, "'{}' requires a complete class", name);
    Vec<Expr*> result;
    if (parts || has_parts || has_bases) {
        for (usize i = 0; i < sd->bases.size(); ++i) {
            MetaEntity b{MetaKind::Base, cls, i};
            if (!visible(b)) { if (!parts) return pred(true); }
            else if (parts) result.push_back(reflect_entity(b, loc));
        }
    }
    if (parts || has_parts || has_fields) {
        for (usize i = 0; i < sd->fields.size(); ++i) {
            MetaEntity field{MetaKind::Member, cls, i};
            if (sd->lib_base && sd->fields[i].name == S___base) continue;
            if (!visible(field)) { if (!parts) return pred(true); }
            else if (parts) result.push_back(reflect_entity(field, loc));
        }
    }
    if (has_parts || has_fields || has_bases) return pred(false);
    if (all) {
        if (sd->is_closure) reflect_closure(cls, loc);
        if (!meta_members_.contains(sd)) {
            // Synthesized aggregates have fields but no parsed class body.
            if (!sd->methods.empty() || !sd->nested.empty() || !sd->statics.empty())
                fatal(loc, "declaration order is unavailable for this class");
            for (usize i = 0; i < sd->fields.size(); ++i)
                meta_members_[sd].push_back({MetaKind::Member, cls, i});
        }
        reflect_specials(cls);
        for (const auto& item : meta_members_[sd]) {
            if (item.kind == MetaKind::Function && (item.function->ineligible || item.function->req_unsat)) continue;
            if (visible(item)) result.push_back(reflect_entity(item, loc));
        }
    } else if (!parts) {
        for (auto& [sym, v] : sd->statics) {
            MetaEntity item{MetaKind::Variable, cls};
            item.variable = v;
            if (visible(item)) result.push_back(reflect_entity(item, loc));
        }
    }
    meta_ranges_.push_back(std::move(result));
    return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
}

}
}
