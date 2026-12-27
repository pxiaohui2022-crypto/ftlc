// MIT License, see LICENSE

#include "front/parser_impl.h"
#include "front/ident_ranges.h"
#include "sema_entities.cpp"

namespace Ftl {
namespace {

#include "front/reflection_generation.cpp"
#include "front/reflection_annotations.cpp"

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
    meta_options_type_ = tag("std::meta::data_member_options");
    meta_member_options_.emplace_back();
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
    if (fn_ && fn_ != global_init_ && depth()) meta_local_aliases_[meta_aliases_.size()] = fn_;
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
            && other.variable == item.variable && other.function == item.function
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
    StringView meta = meta_name(0);
    if (meta.starts_with("op_") || (meta == "operators" && peek(5).kind == Tok::ColonColon)) {
        if (!contains(lx_.includes, "meta")) fatal(loc, "reflection types require <meta>");
        pos_ += 5;
        return meta_operator_value(meta, loc, true);
    }
    usize last = 0;
    int ns = qual_chain(0, &last);
    if (is_ident(S_operator, last)) return reflect_free_operator(ns, last, loc);
    const Entry* entry = peek(last).kind == Tok::Ident ? lookup_q(ns, peek(last).sym) : nullptr;
    if (!entry && peek(last).kind == Tok::Ident)
        if (Expr* c = reflect_concept_name(ns, last, loc)) return c;
    if (Expr* e = reflect_named_entity(entry, last, loc)) return e;
    if (entry && entry->kind == EntryKind::Namespace) {
        pos_ += last + 1;
        return reflect_entity({MetaKind::Namespace, void_type, usize(entry->value)}, loc);
    }
    if (entry && entry->kind == EntryKind::Template) {
        TemplateDef* td = static_cast<TemplateDef*>(entry->p);
        if (peek(last + 1).kind != Tok::Lt) {
            if (!td->is_class && !td->is_var && (td->next || td->plain))
                fatal(loc, "cannot reflect an unresolved overload set");
            pos_ += last + 1;
            return reflect_entity({MetaKind::Template, void_type, 0, td}, loc);
        }
        if (!td->is_class) {
            pos_ += last + 1;
            return reflect_nonclass_specialization(td, parse_template_arg_list(td), loc);
        }
    }
    if (entry && entry->kind == EntryKind::Type && peek(last + 1).kind == Tok::ColonColon)
        if (Expr* e = reflect_qualified_entity(static_cast<Type*>(entry->p), last + 1, loc)) return e;
    if (!is_type_start(0)) fatal(loc, "expected a type or supported member after '^^'");
    usize start = pos_;
    i64 alias = entry && entry->kind == EntryKind::Type ? entry->value : 0;
    if (entry && entry->kind == EntryKind::Template && peek(last + 1).kind == Tok::Lt) {
        auto td = static_cast<TemplateDef*>(entry->p);
        if (td->is_alias && !(td->runtime && td == named_template("basic_string_view"))) {
            pos_ += last + 1;
            Vec<TArg> args = template_args(td, parse_template_arg_list(td));
            if (!is(Tok::Star) && !is(Tok::Amp) && !is(Tok::AmpAmp) && !is(Tok::ColonColon)
                && !is(Tok::KwConst) && !is(Tok::KwVolatile) && !is(Tok::LBrack) && !is(Tok::LParen))
                return reflect_specialization(td, args, instantiate_class(td, args), loc);
            pos_ = start;
        }
    }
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
    if (m.kind == MetaKind::Template && !m.tmpl->is_class && is(Tok::Lt))
        m = reflected(reflect_nonclass_specialization(m.tmpl, parse_template_arg_list(m.tmpl), loc));
    if (!object && (m.kind == MetaKind::Value || m.kind == MetaKind::Object)) return reflection_value(m, loc);
    if (Expr* e = entity_splice(m, object, loc)) return e;
    if (!object && m.kind == MetaKind::Enumerator)
        return int_lit((*enum_scope(m.owner))[m.index].second, m.owner, loc);
    if (!object || m.kind != MetaKind::Member)
        fatal(loc, "reflection does not denote a member of this object or an enumerator");
    object = splice_object(object, m.owner, loc);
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

#include "front/sema_reflection_types.cpp"
#include "front/sema_reflection_templates.cpp"
#include "front/sema_reflection_objects.cpp"
#include "front/sema_reflection_names.cpp"
#include "front/sema_reflection_operators.cpp"
#include "front/sema_reflection_arrays.cpp"

Expr* Parser::reflection_call() {
    SrcLoc loc = peek().loc();
    if (Expr* r = reflection_promotion_call(meta_name(0), loc)) return r;
    if (peek(2).kind == Tok::Ident && interner().name(peek(2).sym) == "is_string_literal")
        return meta_string_literal(loc);
    bool array = peek(2).kind == Tok::Ident && interner().name(peek(2).sym) == "define_static_array";
    StringView name = meta_name(0);
    if (!array && name.empty()) return nullptr;
    ++reflection_queries_;
    if (!contains(lx_.includes, "meta")) fatal(loc, "reflection queries require <meta>");
    init_reflection();
    pos_ += array ? 3 : 5;
    if (name == "operators" || name.starts_with("op_")) return meta_operator_value(name, loc, false);
    if (name == "info") {
        if (accept(Tok::LBrace)) expect(Tok::RBrace);
        else { expect(Tok::LParen); expect(Tok::RParen); }
        return int_lit(0, meta_info_, loc);
    }
    if (name == "data_member_options" && is(Tok::LBrace)) return meta_options_init(initializer());
    if (name == "access_context") {
        expect(Tok::ColonColon);
        StringView how = interner().name(expect(Tok::Ident).sym);
        expect(Tok::LParen);
        expect(Tok::RParen);
        if (how == "unchecked") return int_lit(1, meta_access_, loc);
        if (how == "unprivileged") return int_lit(2, meta_access_, loc);
        if (how == "current") return make_access_context(loc);
        fatal(loc, "unsupported reflection access context '{}'", how);
    }
    if (Expr* r = reflection_type_call(name, loc)) return r;
    if (Expr* r = reflection_template_call(name, loc)) return r;
    Type* extract = nullptr;
    if (name == "extract") {
        expect(Tok::Lt);
        extract = type_name();
        close_angle();
    }
    expect(Tok::LParen);
    if (name == "current_function" || name == "current_class" || name == "current_namespace") {
        expect(Tok::RParen);
        return reflection_scope(name, loc);
    }
    Expr* arg;
    {
        // Reflecting a target specialization does not require its definition.
        Override defer(decl_types_lazy_, decl_types_lazy_ || name == "define_aggregate");
        arg = assignment();
    }
    if (array) {
        expect(Tok::RParen);
        if (Types::unqual(arg->ty) != meta_range_) fatal(loc, "expected a reflection sequence");
        return arg;
    }
    if (name == "symbol_of" || name == "u8symbol_of") {
        expect(Tok::RParen);
        if (Types::unqual(arg->ty) != meta_operator_type()) fatal(loc, "expected std::meta::operators");
        return reflection_query(name, arg, nullptr, meta_text_type(name == "u8symbol_of", loc), loc);
    }
    if (Types::unqual(arg->ty) != meta_info_) fatal(loc, "expected std::meta::info");
    if (name == "data_member_spec" || name == "define_aggregate") return meta_generation_call(name, arg, loc);
    Expr* ctx = nullptr;
    bool access_query = name == "is_accessible" || name == "has_inaccessible_nonstatic_data_members"
        || name == "has_inaccessible_bases" || name == "has_inaccessible_subobjects";
    if (access_query || name == "members_of" || name == "static_data_members_of" || name == "subobjects_of"
        || name == "nonstatic_data_members_of" || name == "bases_of") {
        expect(Tok::Comma);
        ctx = assignment();
        if (Types::unqual(ctx->ty) != meta_access_) fatal(loc, "expected std::meta::access_context");
    } else if (name == "annotations_of_with_type") {
        expect(Tok::Comma);
        ctx = assignment();
        if (Types::unqual(ctx->ty) != meta_info_) fatal(loc, "expected a reflected annotation type");
    }
    expect(Tok::RParen);
    Type* result = nullptr;
    if (access_query) result = bool_type;
    else if (ctx || name == "enumerators_of" || name == "template_arguments_of" || name == "annotations_of") result = meta_range_;
    else if (name == "constant_of" || name == "object_of") result = meta_info_;
    else if (name == "parent_of" || name == "type_of" || name == "dealias" || name == "template_of") result = meta_info_;
    else if (name == "size_of" || name == "bit_size_of" || name == "alignment_of") result = ulong_type;
    else if (name == "identifier_of" || name == "display_string_of" || name == "u8identifier_of"
             || name == "u8display_string_of") result = meta_text_type(name.starts_with("u8"), loc);
    else if (name == "offset_of") result = reflection_offset_type();
    else if (name == "operator_of") result = meta_operator_type();
    else if (name == "source_location_of") {
        u32 sym = interner().intern("source_location");
        need_decl(sym);
        result = typedef_named(sym);
        if (!result || !result->is_struct()) fatal(loc, "std::source_location requires <meta>");
        complete_grown(result);
    }
    else if (extract) result = extract;
    else if (name == "is_type" || name == "is_type_alias" || name == "is_nonstatic_data_member"
             || name == "is_base" || name == "is_enumerator" || name == "is_bit_field" || name == "has_identifier"
             || name == "has_parent" || name == "is_namespace" || name == "has_template_arguments"
             || name == "is_object" || name == "is_value" || name == "is_template" || name == "is_class_template"
             || name == "is_concept" || name == "is_annotation" || name == "is_alias_template" || name == "is_data_member_spec" || name == "is_variable_template"
             || name == "is_function_template" || name == "is_constructor_template"
             || name == "is_conversion_function_template" || name == "is_operator_function_template"
             || name == "is_literal_operator_template") result = bool_type;
    else if (!(result = entity_result(name))) fatal(loc, "unsupported std::meta query '{}'", name);
    return reflection_query(name, arg, ctx, result, loc);
}

Expr* Parser::reflection_query(StringView name, Expr* arg, Expr* aux, Type* result, SrcLoc loc) {
    i64 id, other = 0;
    bool late = fn_ && fn_->constexpr_kind == 3 && !ice_
        && (name == "is_complete_type" || name == "is_enumerable_type");
    if (late || !constant_int(arg, &id) || (aux && !constant_int(aux, &other))) {
        if (!fn_ || fn_->constexpr_kind != 3)
            fatal(loc, "a reflection query requires constant arguments or an immediate function");
        Expr* e = mk(ExprKind::Reflection, result, loc);
        e->ival = interner().intern(name);
        e->a = arg;
        e->b = aux;
        if (name == "extract" && result->kind == TypeKind::Ref) {
            Expr* ref = un(ExprKind::Deref, Types::pointee(result), e);
            ref->xvalue = result->rref;
            return ref;
        }
        return e;
    }
    Expr* value = evaluate_reflection(name, id, other, result, loc);
    if (!result->is_aggregate() || name == "extract") return value;
    Vec<Expr*> args;
    if (value->kind == ExprKind::InitList) return finish_class_cast(result, args, value, false, loc);
    if (value->kind == ExprKind::Str) {
        args.push_back(value);
        args.push_back(int_lit(value->ty->count - 1, ulong_type, loc));
    }
    else {
        args.push_back(int_lit(value->ival / 8, long_type, loc));
        args.push_back(int_lit(value->ival % 8, long_type, loc));
    }
    return finish_class_cast(result, args, nullptr, false, loc);
}

Expr* Parser::evaluate_reflection(StringView name, i64 id, i64 access, Type* result, SrcLoc loc) {
    if (name == "==" || name == "!=") return int_lit((id == access) == (name == "=="), bool_type, loc);
    if (name == "scope" || name == "designating_class" || name == "via")
        return evaluate_access_query(name, id, access, loc);
    if (Expr* r = evaluate_reflection_type(name, id, access, loc)) return r;
    if (Expr* r = evaluate_reflection_template(name, id, access, loc)) return r;
    if (name == "size" || name == "empty" || name == "[]") {
        if (id <= 0 || u64(id) > meta_ranges_.size()) fatal(loc, "expected a reflection sequence");
        const auto& elements = meta_ranges_[usize(id - 1)];
        if (name == "size") return int_lit(i64(elements.size()), ulong_type, loc);
        if (name == "empty") return int_lit(elements.empty(), bool_type, loc);
        if (access < 0 || u64(access) >= elements.size()) fatal(loc, "reflection index out of bounds");
        return elements[usize(access)];
    }
    if (name == "display_string_of" || name == "u8display_string_of" || name == "u8identifier_of") {
        Expr* text = name == "u8identifier_of" ? evaluate_reflection("identifier_of", id, 0, result, loc)
                                               : str_literal(meta_display(id, loc), loc);
        if (name.starts_with("u8")) text->ty = Types::array(char8_type, text->ty->count);
        return text;
    }
    if (name == "source_location_of") return meta_location(id, result, loc);
    if (name == "symbol_of" || name == "u8symbol_of") return meta_operator_symbol(id, name == "u8symbol_of", loc);
    if (id == 0 && name == "dealias") return int_lit(0, meta_info_, loc);
    if (id == 0 && result == bool_type && !name.starts_with("has_inaccessible_"))
        return int_lit(name == "is_accessible", bool_type, loc);
    if (id <= 0 || u64(id) > meta_entities_.size()) fatal(loc, "expected a valid reflection");
    MetaEntity m = meta_entities_[usize(id - 1)];
    if (name == "operator_of") return meta_operator_of(m, loc);
    bool is_concept = m.kind == MetaKind::Template && meta_concepts_.contains(m.tmpl);
    if (name == "is_concept") return int_lit(is_concept, bool_type, loc);
    if (is_concept && name.starts_with("is_") && name.ends_with("_template") && name != "is_template")
        return int_lit(0, bool_type, loc);
    if (name == "is_annotation") return int_lit(m.kind == MetaKind::Annotation, bool_type, loc);
    if (name == "annotations_of" || name == "annotations_of_with_type")
        return meta_annotations_of(id, name == "annotations_of" ? -1 : access, loc);
    if (m.kind == MetaKind::Annotation) {
        if (name == "constant_of") return int_lit(m.value, meta_info_, loc);
        if (name == "extract" || name == "type_of") return evaluate_reflection(name, m.value, 0, result, loc);
        if (name == "has_identifier" || name == "has_parent") return int_lit(0, bool_type, loc);
        if (name == "identifier_of" || name == "parent_of" || name == "alignment_of" || name == "size_of"
            || name == "bit_size_of") fatal(loc, "'{}' does not apply to an annotation", name);
    }
    if (name == "data_member_spec") return meta_member_spec(m, access, loc);
    if (name == "is_data_member_spec") return int_lit(m.kind == MetaKind::DataSpec, bool_type, loc);
    if (m.kind == MetaKind::DataSpec) {
        const auto& spec = meta_member_options_[m.index];
        if (name == "type_of") return reflect_entity({MetaKind::Type, m.owner}, loc);
        if (name == "has_identifier") return int_lit(spec.name != 0, bool_type, loc);
        if (name == "identifier_of") {
            if (!spec.name) fatal(loc, "unnamed data member specification");
            return str_literal(String(interner().name(spec.name)), loc);
        }
        if (name == "has_parent") return int_lit(0, bool_type, loc);
        if (name == "parent_of") fatal(loc, "a data member specification has no parent");
        if (name == "is_bit_field") return int_lit(spec.width >= 0, bool_type, loc);
        if (spec.width >= 0) {
            if (name == "bit_size_of") return int_lit(spec.width, ulong_type, loc);
            if (name == "size_of" || name == "alignment_of") fatal(loc, "bit-field has no byte size or alignment");
        }
        if (name == "alignment_of" && spec.alignment) return int_lit(spec.alignment, ulong_type, loc);
    }
    if (Expr* e = reflection_object_query(name, m, result, loc)) return e;
    if (Expr* e = reflection_specialization_query(name, m, loc)) return e;
    if (Expr* e = entity_query(name, m, access, loc)) return e;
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
                    if (sd->lib_base && f.name == S___base) continue;
                    bool visible;
                    MetaEntity item{MetaKind::Member, t, i};
                    entity_access(item, access, &visible);
                    if (visible) elements.push_back(reflect_entity(item, loc));
                }
            } else {
                for (usize i = 0; i < sd->bases.size(); ++i) {
                    bool visible;
                    MetaEntity item{MetaKind::Base, t, i};
                    entity_access(item, access, &visible);
                    if (visible) elements.push_back(reflect_entity(item, loc));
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
    if (name == "is_template") return pred(m.kind == MetaKind::Template);
    if (name == "is_class_template" || name == "is_alias_template") {
        if (m.kind != MetaKind::Template || !m.tmpl->is_class) return pred(false);
        bool alias = m.tmpl->is_alias && !(m.tmpl->runtime && m.tmpl == named_template("basic_string_view"));
        return pred((name == "is_alias_template") == alias);
    }
    if (name == "has_template_arguments" || name == "template_of" || name == "template_arguments_of") {
        if (m.kind == MetaKind::Type && m.tmpl) {
            if (name == "has_template_arguments") return pred(true);
            if (name == "template_of") return reflect_entity({MetaKind::Template, void_type, 0, m.tmpl}, loc);
            return reflect_template_arguments(m.tmpl, meta_alias_args_.at(m.index), loc);
        }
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
        if (builtin.empty()) {
            Vec<TArg> supplied;
            for (const auto& arg : args) supplied.push_back(arg.second);
            return reflect_template_arguments(td, supplied, loc);
        }
        meta_ranges_.push_back(std::move(elements));
        return int_lit(i64(meta_ranges_.size()), meta_range_, loc);
    }
    if (name == "is_type") return pred(m.kind == MetaKind::Type);
    if (name == "is_type_alias") return pred(m.kind == MetaKind::Type && m.index);
    if (name == "dealias") {
        if (m.kind == MetaKind::Type) m.index = 0, m.tmpl = nullptr;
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
        if (b) {
            i64 type_id = reflect_entity({MetaKind::Type, b->ty}, loc)->ival;
            return evaluate_reflection(name, type_id, 0, result, loc);
        }
        String id;
        if (m.kind == MetaKind::Namespace && m.index) id = interner().name(m.index == usize(qual_std) ? S_std : nss_[m.index].sym);
        else if (m.kind == MetaKind::Template) {
            if (!m.tmpl->is_ctor) id = last_name(interner().name(m.tmpl->name));
            if (id.starts_with("operator") && id.size() > 8 && !std::isalnum(u8(id[8])) && id[8] != '_')
                id.clear();
        }
        else if (m.kind == MetaKind::Type && m.index) {
            if (!m.tmpl) id = interner().name(meta_aliases_[m.index - 1].first);
        }
        else if (f && f->name) id = interner().name(f->name);
        else if (enumerator) id = interner().name(enumerator->first);
        else if (m.kind == MetaKind::Type && !m.owner->cv && t->is_struct() && t->sd && t->sd->name && !t->sd->tmpl
                 && !t->sd->str_view && !t->sd->gnu_string && !t->is_string() && !t->sd->is_closure
                 && interner().name(t->sd->name) != "__anon_struct")
            id = last_name(interner().name(t->sd->name));
        else if (m.kind == MetaKind::Type && !m.owner->cv && t->is_enum && enum_def(t) && !enum_def(t)->anon)
            id = last_name(enum_def(t)->key);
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
        return int_lit(name == "size_of" ? type->size : f && f->align ? f->align : type->align, ulong_type, loc);
    }
    if (name == "extract") {
        if (!enumerator || !same_type(result, t)) fatal(loc, "enumerator extraction requires its enumeration type");
        return int_lit(enumerator->second, t, loc);
    }
    fatal(loc, "unsupported std::meta query '{}'", name);
}

}
}
