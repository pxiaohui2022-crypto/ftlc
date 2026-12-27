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

i64 Parser::alias_identity(u32 sym) {
    if (!lex_options.reflection || !cxx() || in_runtime()) return 0;
    // Type entries normally hold the canonical type alone. A negative value
    // records a distinct C++ alias declaration without changing type equality.
    meta_aliases_.push_back(sym);
    return -i64(meta_aliases_.size());
}

Expr* Parser::reflect_entity(MetaEntity item, SrcLoc loc) {
    init_reflection();
    // Use type identity and declaration order, never a field address or an
    // enumerator value. Distinct enumerators may have the same value.
    usize i = 0;
    for (; i < meta_entities_.size(); ++i) {
        const auto& other = meta_entities_[i];
        if (other.kind == item.kind && other.index == item.index && same_type_cv(other.owner, item.owner)) break;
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
    if (is(Tok::Ident) && peek(1).kind == Tok::ColonColon && peek(2).kind == Tok::Ident) {
        if (Type* t = typedef_named(peek().sym)) {
            u32 name = peek(2).sym;
            complete_grown(t);
            if (t->is_struct() && t->sd)
                for (usize i = 0; i < t->sd->fields.size(); ++i)
                    if (t->sd->fields[i].name == name) {
                        check_member_access(t, name, loc);
                        pos_ += 3;
                        return reflect_entity({MetaKind::Member, t, i}, loc);
                    }
            if (const auto* values = enum_scope(t))
                for (usize i = 0; i < values->size(); ++i)
                    if ((*values)[i].first == name) {
                        pos_ += 3;
                        return reflect_entity({MetaKind::Enumerator, t, i}, loc);
                    }
        }
    }
    if (!is_type_start(0)) fatal(loc, "expected a type or supported member after '^^'");
    usize start = pos_;
    const Entry* entry = is(Tok::Ident) ? lookup(peek().sym) : nullptr;
    i64 alias = entry && entry->kind == EntryKind::Type ? entry->value : 0;
    Type* type = type_name();
    usize index = pos_ == start + 1 && alias < 0 && alias >= -i64(meta_aliases_.size()) ? usize(-alias) : 0;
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
    Vec<Expr*> elements;
    reflection_elements(e, elements);
    SrcLoc loc = peek().loc();
    if (accept(Tok::LBrack)) {
        i64 index = const_int(assignment());
        expect(Tok::RBrack);
        if (index < 0 || u64(index) >= elements.size()) fatal(loc, "reflection index out of bounds");
        return elements[usize(index)];
    }
    expect(Tok::Dot);
    StringView method = interner().name(expect(Tok::Ident).sym);
    expect(Tok::LParen);
    expect(Tok::RParen);
    if (method == "size") return int_lit(i64(elements.size()), ulong_type, loc);
    if (method == "empty") return int_lit(elements.empty(), bool_type, loc);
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
    MetaEntity m = reflected(arg);
    Type* t = m.kind == MetaKind::Type ? Types::unqual(m.owner) : m.owner;
    bool members = name == "nonstatic_data_members_of", bases = name == "bases_of";
    if (members || bases || name == "enumerators_of") {
        if (m.kind != MetaKind::Type) fatal(loc, "'{}' requires a reflection of a type", name);
        Vec<Expr*> elements;
        if (members || bases) {
            expect(Tok::Comma);
            Expr* ctx = assignment();
            i64 access;
            if (Types::unqual(ctx->ty) != meta_access_ || !constant_int(ctx, &access) || access < 1
                || u64(access) > meta_contexts_.size() + 2)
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
        expect(Tok::RParen);
        meta_ranges_.push_back(std::move(elements));
        return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
    }
    expect(Tok::RParen);
    const Field* f = m.kind == MetaKind::Member ? &t->sd->fields[m.index] : nullptr;
    const BaseSpec* b = m.kind == MetaKind::Base ? &t->sd->bases[m.index] : nullptr;
    const auto* enumerator = m.kind == MetaKind::Enumerator ? &(*enum_scope(t))[m.index] : nullptr;
    auto pred = [&](bool v) { return int_lit(v, bool_type, loc); };
    if (name == "is_type") return pred(m.kind == MetaKind::Type);
    if (name == "is_type_alias") return pred(m.kind == MetaKind::Type && m.index);
    if (name == "dealias") {
        if (m.kind == MetaKind::Type) m.index = 0;
        return reflect_entity(m, loc);
    }
    if (name == "is_base") return pred(b);
    if (name == "parent_of" && (f || enumerator || b)) return reflect_entity({MetaKind::Type, t}, loc);
    if (name == "is_nonstatic_data_member") return pred(f);
    if (name == "is_enumerator") return pred(enumerator);
    if (name == "is_bit_field") return pred(f && f->bit_width);
    if (name == "identifier_of" || name == "has_identifier") {
        String id;
        if (m.kind == MetaKind::Type && m.index) id = interner().name(meta_aliases_[m.index - 1]);
        else if (f && f->name) id = interner().name(f->name);
        else if (enumerator) id = interner().name(enumerator->first);
        else if (!b && t->is_struct() && t->sd && t->sd->name) id = last_name(interner().name(t->sd->name));
        else if (!b && t->is_enum && enum_def(t) && !enum_def(t)->anon) id = last_name(enum_def(t)->key);
        if (name == "has_identifier") return pred(!id.empty());
        if (id.empty()) fatal(loc, "this reflection has no identifier");
        u32 sym = interner().intern("string_view");
        need_decl(sym);
        Type* view = typedef_named(sym);
        if (!view || !is_str_view(view)) fatal(loc, "std::string_view is unavailable");
        Vec<Expr*> args{str_literal(id, loc)};
        return finish_class_cast(view, args, nullptr, false, loc);
    }
    if (name == "type_of") {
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
        Vec<Expr*> args{int_lit(bits / 8, long_type, loc), int_lit(bits % 8, long_type, loc)};
        return finish_class_cast(reflection_offset_type(), args, nullptr, false, loc);
    }
    if (name == "bit_size_of" || name == "size_of" || name == "alignment_of") {
        Type* type = f ? f->ty : b ? b->ty : t;
        complete_grown(type);
        if (enumerator || !type->size) fatal(loc, "expected a complete object type or subobject");
        if (name == "bit_size_of") return int_lit(f && f->bit_width ? f->bit_width : type->size * 8, ulong_type, loc);
        if (f && f->bit_width) fatal(loc, "bit-field has no byte size or alignment");
        return int_lit(name == "size_of" ? type->size : type->align, ulong_type, loc);
    }
    if (extract) {
        if (!enumerator || !same_type(extract, t)) fatal(loc, "enumerator extraction requires its enumeration type");
        return int_lit(enumerator->second, t, loc);
    }
    fatal(loc, "unsupported std::meta query '{}'", name);
}

}
}
