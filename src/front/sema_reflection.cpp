// MIT License, see LICENSE

#include "front/parser_impl.h"

namespace Ftl {
namespace {

StringView Parser::meta_name(usize k) const {
    if (!is_ident(S_std, k) || peek(k + 1).kind != Tok::ColonColon || peek(k + 2).kind != Tok::Ident
        || interner().name(peek(k + 2).sym) != "meta" || peek(k + 3).kind != Tok::ColonColon
        || peek(k + 4).kind != Tok::Ident)
        return {};
    return interner().name(peek(k + 4).sym);
}

void Parser::init_reflection() {
    if (meta_info_) return;
    // Use distinct compiler-owned scoped types so a regular integer isn't an
    // information value, and a range cannot be passed in place of its element.
    auto tag = [&](String key) {
        Type* t = arena().make<Type>();
        *t = *ulong_type;
        t->ptr_cache = t->unq = t->quals = nullptr;
        t->is_enum = true;
        EnumDef& d = enums_[t];
        d.key = std::move(key);
        d.defined = d.scoped = d.fixed = d.lib = true;
        return t;
    };
    meta_info_ = tag("std::meta::info");
    meta_range_ = tag("<reflection sequence>");
    meta_access_ = tag("std::meta::access_context");
}

bool Parser::consteval_only_type(Type* type) const {
    if (!meta_info_) return false;
    // Pointers can lead back to a containing class. Visit each canonical type
    // once, including bases and function signatures, without recursing.
    SmallVec<Type*, 8> pending;
    UnorderedSet<Type*> seen;
    pending.push_back(type);
    while (!pending.empty()) {
        Type* t = pending.back();
        pending.pop_back();
        if (!t) continue;
        t = Types::unqual(t);
        if (reflection_type(t)) return true;
        if (t->is_arith() || !seen.insert(t).second) continue;
        if (t->is_ptr() || t->kind == TypeKind::Ref || t->kind == TypeKind::Array || t->kind == TypeKind::Func
            || t->is_vector())
            pending.push_back(t->base);
        if (t->kind == TypeKind::Func)
            for (Type* p : t->params) pending.push_back(p);
        if (t->is_struct() && t->sd) {
            for (const Field& f : t->sd->fields) pending.push_back(f.ty);
            for (const BaseSpec& b : t->sd->bases) pending.push_back(b.ty);
        }
    }
    return false;
}

bool Parser::runtime_reflection(const Expr* e) const {
    if (!meta_info_ || !e || consteval_depth_ || (fn_ && fn_->constexpr_kind == 3) || unevaluated()) return false;
    SmallVec<const Expr*, 8> pending;
    pending.push_back(e);
    while (!pending.empty()) {
        const Expr* x = pending.back();
        pending.pop_back();
        if (x->kind == ExprKind::Reflection || reflection_type(Types::unqual(x->ty))) return true;
        if (x->a) pending.push_back(x->a);
        if (x->b) pending.push_back(x->b);
        if (x->third()) pending.push_back(x->third());
        for (const Expr* arg : x->cargs()) if (arg) pending.push_back(arg);
    }
    return false;
}

i64 Parser::alias_identity(u32 sym) {
    if (!lex_options.reflection || !cxx() || in_runtime()) return 0;
    // Type entries normally hold the canonical type alone. A negative value
    // records a distinct C++ alias declaration without changing type equality.
    meta_aliases_.push_back({sym, cur_ns_});
    return -i64(meta_aliases_.size());
}

Expr* Parser::reflect_entity(MetaEntity item, SrcLoc loc) {
    init_reflection();
    // Use type identity and declaration order, never a field address or an
    // enumerator value. Distinct enumerators may have the same value.
    usize i = 0;
    for (; i < meta_entities_.size(); ++i) {
        const auto& other = meta_entities_[i];
        if (other.kind == item.kind && other.index == item.index && other.tmpl == item.tmpl
            && other.value == item.value && same_type_cv(other.owner, item.owner)) break;
    }
    if (i == meta_entities_.size()) meta_entities_.push_back(item);
    return int_lit(i64(i + 1), meta_info_, loc);
}

Parser::MetaEntity Parser::reflected(Expr* e) {
    i64 id;
    if (Types::unqual(e->ty) != meta_info_ || !constant_int(e, &id) || id <= 0 || u64(id) > meta_entities_.size())
        fatal(e->loc, "expected a constant std::meta::info");
    return meta_entities_[usize(id - 1)];
}

Expr* Parser::reflection_operand() {
    ++reflection_queries_;
    SrcLoc loc = next().loc();
    expect(Tok::Caret);
    if (is(Tok::ColonColon) && peek(1).kind != Tok::Ident) {
        next();
        return reflect_entity({MetaKind::Namespace, void_type, 0}, loc);
    }
    if (is_ident(S_std) && peek(1).kind != Tok::ColonColon) {
        next();
        return reflect_entity({MetaKind::Namespace, void_type, usize(qual_std)}, loc);
    }
    usize last = 0;
    int ns = qual_chain(0, &last);
    const Entry* entry = peek(last).kind == Tok::Ident ? lookup_q(ns, peek(last).sym) : nullptr;
    if (entry && entry->kind == EntryKind::Namespace) {
        pos_ += last + 1;
        return reflect_entity({MetaKind::Namespace, void_type, usize(entry->value)}, loc);
    }
    if (entry && entry->kind == EntryKind::Template && peek(last + 1).kind != Tok::Lt) {
        TemplateDef* td = static_cast<TemplateDef*>(entry->p);
        if ((!td->is_class || td->is_alias) && !(td->runtime && td == named_template("basic_string_view")))
            fatal(loc, "expected a class template");
        pos_ += last + 1;
        return reflect_entity({MetaKind::Template, void_type, 0, td}, loc);
    }
    if (entry && entry->kind == EntryKind::Type && peek(last + 1).kind == Tok::ColonColon
        && peek(last + 2).kind == Tok::Ident) {
        if (Type* t = static_cast<Type*>(entry->p)) {
            u32 name = peek(last + 2).sym;
            complete_grown(t);
            if (t->is_struct() && t->sd)
                for (usize i = 0; i < t->sd->fields.size(); ++i)
                    if (t->sd->fields[i].name == name) {
                        check_member_access(t, name, loc);
                        pos_ += last + 3;
                        return reflect_entity({MetaKind::Member, t, i}, loc);
                    }
            if (const auto* values = enum_scope(t))
                for (usize i = 0; i < values->size(); ++i)
                    if ((*values)[i].first == name) {
                        pos_ += last + 3;
                        return reflect_entity({MetaKind::Enumerator, t, i}, loc);
                    }
        }
    }
    if (!is_type_start(0)) fatal(loc, "expected a type or supported member after '^^'");
    usize start = pos_;
    i64 alias = entry && entry->kind == EntryKind::Type ? entry->value : 0;
    Type* type = type_name();
    usize index = pos_ == start + last + 1 && alias < 0 && alias >= -i64(meta_aliases_.size()) ? usize(-alias) : 0;
    // The runtime implements these two standard aliases as concrete classes.
    // Keep the alias reflection distinct from the canonical type seen in ^^T.
    if (!index && ns == qual_std && pos_ == start + last + 1 && type->is_struct() && type->sd
        && (type->is_string() || type->sd->gnu_string || type->sd->str_view)) {
        u32 sym = toks_[start + last].sym;
        for (; index < meta_aliases_.size(); ++index)
            if (meta_aliases_[index].first == sym && meta_aliases_[index].second == usize(qual_std)) break;
        if (index == meta_aliases_.size()) meta_aliases_.push_back({sym, usize(qual_std)});
        ++index;
    }
    return reflect_entity({MetaKind::Type, type, index}, loc);
}

Parser::MetaEntity Parser::reflection_splice() {
    ++reflection_queries_;
    expect(Tok::LBrack);
    expect(Tok::Colon);
    auto m = reflected(assignment());
    expect(Tok::Colon);
    expect(Tok::RBrack);
    return m;
}

Expr* Parser::splice_value(Expr* object) {
    SrcLoc loc = peek().loc();
    MetaEntity m = reflection_splice();
    if (!object && m.kind == MetaKind::Enumerator)
        return int_lit((*enum_scope(m.owner))[m.index].second, m.owner, loc);
    if (!object || m.kind != MetaKind::Member || !same_type(object->ty, m.owner))
        fatal(loc, "reflection does not denote a member of this object or an enumerator");
    const Field& f = m.owner->sd->fields[m.index];
    return field_of(object, f.offset, &f, object->xvalue || is_rvalue(object));
}

Type* Parser::reflection_offset_type() {
    u32 sym = interner().intern("__ftl_member_offset");
    need_decl(sym);
    Type* ty = typedef_named(sym);
    if (!ty || !ty->is_struct()) fatal(peek().loc(), "std::meta::member_offset requires <meta>");
    return ty;
}

bool Parser::reflection_elements(Expr* range, Vec<Expr*>& elements) {
    if (!meta_range_ || Types::unqual(range->ty) != meta_range_) return false;
    i64 id;
    if (!constant_int(range, &id) || id <= 0 || u64(id) > meta_ranges_.size())
        fatal(range->loc, "expected a constant reflection sequence");
    elements = meta_ranges_[usize(id - 1)];
    return true;
}

Expr* Parser::reflection_subscript(Expr* e) {
    ++reflection_queries_;
    SrcLoc loc = peek().loc();
    if (accept(Tok::LBrack)) {
        Expr* index = assignment();
        expect(Tok::RBrack);
        if (!index->ty->is_integer() || scoped_enum(index->ty)) fatal(loc, "expected an integer index");
        return reflection_query("[]", e, index, meta_info_, loc);
    }
    expect(Tok::Dot);
    StringView method = interner().name(expect(Tok::Ident).sym);
    expect(Tok::LParen);
    expect(Tok::RParen);
    if (method == "size" || method == "empty")
        return reflection_query(method, e, nullptr, method == "size" ? ulong_type : bool_type, loc);
    fatal(loc, "unsupported reflection sequence operation '{}'", method);
}

Expr* Parser::reflection_call() {
    SrcLoc loc = peek().loc();
    bool array = peek(2).kind == Tok::Ident && interner().name(peek(2).sym) == "define_static_array";
    StringView name = meta_name(0);
    if (!array && name.empty()) return nullptr;
    ++reflection_queries_;
    if (!contains(lx_.includes, "meta")) fatal(loc, "reflection queries require <meta>");
    init_reflection();
    pos_ += array ? 3 : 5;
    if (name == "access_context") {
        expect(Tok::ColonColon);
        StringView how = interner().name(expect(Tok::Ident).sym);
        expect(Tok::LParen);
        expect(Tok::RParen);
        if (how == "unchecked") return int_lit(1, meta_access_, loc);
        if (how == "unprivileged") return int_lit(2, meta_access_, loc);
        if (how == "current") {
            AccessClasses cl;
            access_classes(fn_ == global_init_ ? nullptr : fn_, cl);
            if (cl.empty()) return int_lit(2, meta_access_, loc);
            meta_contexts_.push_back(std::move(cl));
            return int_lit(i64(meta_contexts_.size() + 2), meta_access_, loc);
        }
        fatal(loc, "unsupported reflection access context '{}'", how);
    }
    Type* extract = nullptr;
    if (name == "extract") {
        expect(Tok::Lt);
        extract = type_name();
        close_angle();
    }
    expect(Tok::LParen);
    Expr* arg = assignment();
    if (array) {
        expect(Tok::RParen);
        if (Types::unqual(arg->ty) != meta_range_) fatal(loc, "expected a reflection sequence");
        return arg;
    }
    if (Types::unqual(arg->ty) != meta_info_) fatal(loc, "expected std::meta::info");
    Expr* ctx = nullptr;
    if (name == "nonstatic_data_members_of" || name == "bases_of") {
        expect(Tok::Comma);
        ctx = assignment();
        if (Types::unqual(ctx->ty) != meta_access_) fatal(loc, "expected std::meta::access_context");
    }
    expect(Tok::RParen);
    Type* result = nullptr;
    if (ctx || name == "enumerators_of" || name == "template_arguments_of") result = meta_range_;
    else if (name == "parent_of" || name == "type_of" || name == "dealias" || name == "template_of") result = meta_info_;
    else if (name == "size_of" || name == "bit_size_of" || name == "alignment_of") result = ulong_type;
    else if (name == "identifier_of") {
        u32 sym = interner().intern("string_view");
        need_decl(sym);
        result = typedef_named(sym);
        if (!result || !is_str_view(result)) fatal(loc, "std::string_view is unavailable");
    } else if (name == "offset_of") result = reflection_offset_type();
    else if (extract) result = extract;
    else if (name == "is_type" || name == "is_type_alias" || name == "is_nonstatic_data_member"
             || name == "is_base" || name == "is_enumerator" || name == "is_bit_field" || name == "has_identifier"
             || name == "has_parent" || name == "is_namespace" || name == "has_template_arguments"
             || name == "is_value" || name == "is_template" || name == "is_class_template") result = bool_type;
    else fatal(loc, "unsupported std::meta query '{}'", name);
    return reflection_query(name, arg, ctx, result, loc);
}

Expr* Parser::reflection_query(StringView name, Expr* arg, Expr* aux, Type* result, SrcLoc loc) {
    i64 id, other = 0;
    if (!constant_int(arg, &id) || (aux && !constant_int(aux, &other))) {
        if (!fn_ || fn_->constexpr_kind != 3)
            fatal(loc, "a reflection query requires constant arguments or an immediate function");
        Expr* e = mk(ExprKind::Reflection, result, loc);
        e->ival = interner().intern(name);
        e->a = arg;
        e->b = aux;
        return e;
    }
    Expr* value = evaluate_reflection(name, id, other, result, loc);
    if (!result->is_aggregate()) return value;
    Vec<Expr*> args;
    if (name == "identifier_of") args.push_back(value);
    else {
        args.push_back(int_lit(value->ival / 8, long_type, loc));
        args.push_back(int_lit(value->ival % 8, long_type, loc));
    }
    return finish_class_cast(result, args, nullptr, false, loc);
}

Expr* Parser::evaluate_reflection(StringView name, i64 id, i64 access, Type* result, SrcLoc loc) {
    if (name == "==" || name == "!=") return int_lit((id == access) == (name == "=="), bool_type, loc);
    if (name == "size" || name == "empty" || name == "[]") {
        if (id <= 0 || u64(id) > meta_ranges_.size()) fatal(loc, "expected a reflection sequence");
        const auto& elements = meta_ranges_[usize(id - 1)];
        if (name == "size") return int_lit(i64(elements.size()), ulong_type, loc);
        if (name == "empty") return int_lit(elements.empty(), bool_type, loc);
        if (access < 0 || u64(access) >= elements.size()) fatal(loc, "reflection index out of bounds");
        return elements[usize(access)];
    }
    if (id <= 0 || u64(id) > meta_entities_.size()) fatal(loc, "expected a valid reflection");
    MetaEntity m = meta_entities_[usize(id - 1)];
    Type* t = m.kind == MetaKind::Type ? Types::unqual(m.owner) : m.owner;
    bool members = name == "nonstatic_data_members_of", bases = name == "bases_of";
    if (members || bases || name == "enumerators_of") {
        if (m.kind != MetaKind::Type) fatal(loc, "'{}' requires a reflection of a type", name);
        Vec<Expr*> elements;
        if (members || bases) {
            if (access < 1 || u64(access) > meta_contexts_.size() + 2)
                fatal(loc, "expected a constant std::meta::access_context");
            complete_grown(t);
            if (!t->is_struct() || !t->sd || !t->sd->complete) fatal(loc, "'{}' requires a complete class", name);
            StructDef* sd = t->sd;
            if (members) {
                for (usize i = 0; i < sd->fields.size(); ++i) {
                    const Field& f = sd->fields[i];
                    AccessQuery q{f.name, nullptr, nullptr};
                    if ((sd->lib_base && f.name == S___base) || (access == 2 && own_access(sd, q) != 0)
                        || (access > 2 && !accessible_in(sd, q, sd, true, meta_contexts_[access - 3]))) continue;
                    elements.push_back(reflect_entity({MetaKind::Member, t, i}, loc));
                }
            } else {
                for (usize i = 0; i < sd->bases.size(); ++i) {
                    const BaseSpec& b = sd->bases[i];
                    if ((access == 2 && !b.is_public)
                        || (access > 2 && !base_accessible(sd, b.ty->sd, meta_contexts_[access - 3]))) continue;
                    elements.push_back(reflect_entity({MetaKind::Base, t, i}, loc));
                }
            }
        } else {
            const auto* values = enum_scope(t);
            if (!values) fatal(loc, "'enumerators_of' requires a defined enumeration");
            for (usize i = 0; i < values->size(); ++i)
                elements.push_back(reflect_entity({MetaKind::Enumerator, t, i}, loc));
        }
        meta_ranges_.push_back(std::move(elements));
        return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
    }
    const Field* f = m.kind == MetaKind::Member ? &t->sd->fields[m.index] : nullptr;
    const BaseSpec* b = m.kind == MetaKind::Base ? &t->sd->bases[m.index] : nullptr;
    const auto* enumerator = m.kind == MetaKind::Enumerator ? &(*enum_scope(t))[m.index] : nullptr;
    auto pred = [&](bool v) { return int_lit(v, bool_type, loc); };
    if (name == "is_value") return pred(m.kind == MetaKind::Value);
    if (name == "is_template" || name == "is_class_template") return pred(m.kind == MetaKind::Template);
    if (name == "has_template_arguments" || name == "template_of" || name == "template_arguments_of") {
        StructDef* sd = m.kind == MetaKind::Type && !m.index && t->is_struct() ? t->sd : nullptr;
        TemplateDef* td = sd ? (sd->spec_of ? sd->spec_of : sd->tmpl) : nullptr;
        Vec<Type*> builtin;
        if (sd && (t->is_string() || sd->gnu_string || native_vector_element(t))) {
            if (!builtin_ttp_view(t, &td, builtin)) fatal(loc, "missing standard template metadata");
        } else if (sd && sd->str_view) {
            td = named_template("basic_string_view");
            TemplateDef* tr = hook_template(HookId::lib_char_traits);
            if (!td || !tr) fatal(loc, "missing template metadata for std::string_view");
            builtin = {char_type, instantiate_class(tr, {TArg{char_type}})};
        }
        if (name == "has_template_arguments") return pred(td);
        if (!td) fatal(loc, "'{}' requires a class template specialization", name);
        if (name == "template_of") return reflect_entity({MetaKind::Template, void_type, 0, td}, loc);
        if (t->is_vector()) vector_bindings(t);
        const auto& args = sd->primary_args.empty() ? sd->bindings : sd->primary_args;
        Vec<Expr*> elements;
        for (Type* type : builtin) elements.push_back(reflect_entity({MetaKind::Type, type}, loc));
        for (usize i = 0; builtin.empty() && i < args.size(); ++i) {
            const auto& arg = args[i].second;
            if (arg.obj || arg.fn || arg.tt || arg.vph)
                fatal(loc, "only type and integral template arguments are supported");
            if (is_arg_pack(arg.ty)) {
                for (Type* type : arg.ty->params) {
                    if (type->ntv) fatal(loc, "non-type template argument packs are not supported");
                    elements.push_back(reflect_entity({MetaKind::Type, type}, loc));
                }
            } else if (arg.ty) elements.push_back(reflect_entity({MetaKind::Type, arg.ty}, loc));
            else {
                Type* type = arg.vty ? arg.vty : nttp_declared_int(td, tparam_at(td, i));
                if (!type || !type->is_integer()) fatal(loc, "expected an integral template argument");
                elements.push_back(reflect_entity({MetaKind::Value, type, 0, nullptr, arg.value}, loc));
            }
        }
        meta_ranges_.push_back(std::move(elements));
        return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
    }
    if (name == "is_type") return pred(m.kind == MetaKind::Type);
    if (name == "is_type_alias") return pred(m.kind == MetaKind::Type && m.index);
    if (name == "dealias") {
        if (m.kind == MetaKind::Type) m.index = 0;
        return reflect_entity(m, loc);
    }
    if (name == "is_base") return pred(b);
    if (name == "is_namespace") return pred(m.kind == MetaKind::Namespace);
    if (name == "parent_of" || name == "has_parent") {
        bool has = name == "has_parent";
        if (f || enumerator || b) return has ? pred(true) : reflect_entity({MetaKind::Type, t}, loc);
        usize ns = 0;
        if (m.kind == MetaKind::Namespace && m.index) {
            if (m.index != usize(qual_std)) ns = nss_[m.index].parent;
        } else if (m.kind == MetaKind::Template) ns = m.tmpl->runtime ? usize(qual_std) : m.tmpl->ns;
        else if (m.kind == MetaKind::Type && m.index) ns = meta_aliases_[m.index - 1].second;
        else if (t->is_struct() && t->sd) {
            if (t->sd->outer) return has ? pred(true) : reflect_entity({MetaKind::Type, t->sd->outer}, loc);
            ns = t->sd->ns;
            if (!ns && !t->sd->user_class) ns = usize(qual_std);
        } else if (const auto* def = enum_def(t)) {
            if (def->cls) return has ? pred(true) : reflect_entity({MetaKind::Type, def->cls}, loc);
            ns = def->ns;
        } else {
            if (has) return pred(false);
            fatal(loc, "this reflection has no parent");
        }
        return has ? pred(true) : reflect_entity({MetaKind::Namespace, void_type, ns}, loc);
    }
    if (name == "is_nonstatic_data_member") return pred(f);
    if (name == "is_enumerator") return pred(enumerator);
    if (name == "is_bit_field") return pred(f && f->bit_width);
    if (name == "identifier_of" || name == "has_identifier") {
        String id;
        if (m.kind == MetaKind::Namespace && m.index) id = interner().name(m.index == usize(qual_std) ? S_std : nss_[m.index].sym);
        else if (m.kind == MetaKind::Template) id = last_name(interner().name(m.tmpl->name));
        else if (m.kind == MetaKind::Type && m.index) id = interner().name(meta_aliases_[m.index - 1].first);
        else if (f && f->name) id = interner().name(f->name);
        else if (enumerator) id = interner().name(enumerator->first);
        else if (!b && t->is_struct() && t->sd && t->sd->name && !t->sd->tmpl
                 && !t->sd->str_view && !t->sd->gnu_string && !t->is_string())
            id = last_name(interner().name(t->sd->name));
        else if (!b && t->is_enum && enum_def(t) && !enum_def(t)->anon) id = last_name(enum_def(t)->key);
        if (name == "has_identifier") return pred(!id.empty());
        if (id.empty()) fatal(loc, "this reflection has no identifier");
        return str_literal(id, loc);
    }
    if (name == "type_of") {
        if (m.kind == MetaKind::Value) return reflect_entity({MetaKind::Type, t}, loc);
        if (!f && !b && !enumerator) fatal(loc, "'type_of' requires a typed declaration");
        Type* type = f ? f->ty : b ? b->ty : t;
        if (f && f->is_const) type = Types::qual(type, Type::cv_const);
        if (f && f->is_volatile) type = Types::qual(type, Type::cv_volatile);
        return reflect_entity({MetaKind::Type, type}, loc);
    }
    if (name == "offset_of") {
        if (!f && !b) fatal(loc, "'offset_of' requires a member or base");
        if (b && b->is_virtual) fatal(loc, "a virtual base has no fixed offset");
        i64 bits = f ? i64(f->offset) * 8 + f->bit_offset : i64(b->offset) * 8;
        return int_lit(bits, long_type, loc);
    }
    if (name == "bit_size_of" || name == "size_of" || name == "alignment_of") {
        Type* type = f ? f->ty : b ? b->ty : t;
        complete_grown(type);
        if (enumerator || !type->size) fatal(loc, "expected a complete object type or subobject");
        if (name == "bit_size_of") return int_lit(f && f->bit_width ? f->bit_width : type->size * 8, ulong_type, loc);
        if (f && f->bit_width) fatal(loc, "bit-field has no byte size or alignment");
        return int_lit(name == "size_of" ? type->size : type->align, ulong_type, loc);
    }
    if (name == "extract") {
        if (m.kind == MetaKind::Value) {
            if (!same_type(result, t)) fatal(loc, "template argument extraction requires its declared type");
            return int_lit(m.value, t, loc);
        }
        if (!enumerator || !same_type(result, t)) fatal(loc, "enumerator extraction requires its enumeration type");
        return int_lit(enumerator->second, t, loc);
    }
    fatal(loc, "unsupported std::meta query '{}'", name);
}

}
}
