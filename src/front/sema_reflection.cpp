// MIT License, see LICENSE

#include "front/parser_impl.h"
#include "front/ident_ranges.h"
#include "sema_entities.cpp"

namespace Ftl {
namespace {

#include "front/reflection_generation.cpp"
#include "front/reflection_annotations.cpp"

void Parser::declare_meta_namespace() {
    init_reflection();
    meta_sym_ = interner().intern("meta");
    meta_namespace_ = Entry{EntryKind::Namespace, 0, nullptr, i64(nss_.size()), true, 0, false, true};
    nss_.push_back({meta_sym_, 0, false, true, {}});
    // Keep reflection_range a real concept so constraints, requires and
    // reflection of the concept itself all share the same definition.
    u32 sym = interner().intern("__ftl_reflection_range");
    need_decl(sym);
    if (auto it = concept_defs_.find(sym); it != concept_defs_.end()) {
        declare(interner().intern("__ftl_meta_info"), EntryKind::Type, meta_info_, 0, {});
        ConceptDef* cd = arena().make<ConceptDef>(*it->second);
        cd->td = arena().make<TemplateDef>(*cd->td);
        cd->ns = cd->td->ns = u32(meta_namespace_.value);
        cd->td->name = interner().intern("reflection_range");
        add_concept(cd->td->name, cd);
    }
}

bool Parser::meta_std_builtin(StringView n) {
    return n == "define_static_array" || n == "define_static_string" ||
           n == "define_static_object" || n == "is_string_literal";
}

Parser::MetaName Parser::meta_name(usize k, bool call) const {
    if (in_runtime()) return {};
    usize start = k;
    if (peek(k).kind == Tok::ColonColon) ++k;
    if (peek(k).kind != Tok::Ident) return {};
    usize last = k;
    int ns = qual_none;
    if (is_ident(S_std, k) && peek(k+1).kind == Tok::ColonColon) {
        last = k+2;
        ns = qual_std;
        if (peek(last).kind == Tok::Ident && interner().name(peek(last).sym) == "meta" &&
            peek(last+1).kind == Tok::ColonColon && peek(last+2).kind == Tok::Ident)
            return {interner().name(peek(last+2).sym), last+3-start};
    } else if (!meta_sym_) return {};
    else if (peek(k+1).kind == Tok::ColonColon || k != start) ns = qual_chain(start, &last);
    if (peek(last).kind != Tok::Ident) return {};
    u32 sym = peek(last).sym;
    StringView n = interner().name(sym);
    usize len = last+1-start;
    if (ns == qual_std) return meta_std_builtin(n) ? MetaName{n, len, true} : MetaName{};
    if (ns == meta_namespace_.value && meta_sym_) return {n, len};
    if (!meta_sym_ || (!meta_std_builtin(n) && !meta_builtin(n))) return {};
    const Entry* e = lookup_q(ns, sym);
    if (e && e->kind == EntryKind::Meta) return {n, len, e->value == qual_std};
    if (ns != qual_none || (e && !e->rt)) return {};
    if (meta_std_builtin(n)) return standard_using(sym,false) ? MetaName{n,len,true} : MetaName{};
    if (ns_rank(u32(meta_namespace_.value)) >= 0) return {n,len};
    // An unqualified query can be found by ADL through an info argument.
    // Reflection of an ordinary object, and operations without parameters,
    // need an explicit qualification or a using-declaration.
    if (!call || (peek(last+1).kind != Tok::LParen && !(n == "extract" && peek(last+1).kind == Tok::Lt))
        || n.starts_with("reflect_") || n.starts_with("current_") || n == "info" || n == "access_context"
        || n == "member_offset" || n == "data_member_options" || n == "operators" || n == "exception") return {};
    return {n,len};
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
            if (t->sd->complete)
                for (const BaseSpec& b : t->sd->bases) pending.push_back(b.ty);
        }
    }
    return false;
}

void Parser::check_meta_pointer(Expr* init, SrcLoc loc) {
    if (init && init->kind == ExprKind::InitList) {
        for (Expr* arg : init->cargs()) check_meta_pointer(arg, loc);
        return;
    }
    if (!init || !init->ty->is_ptr() || init->ty->base->kind != TypeKind::Func || !consteval_only_type(init->ty))
        return;
    ConstVal v = const_value(init);
    if (v.kind == ConstVal::Int && v.i >= first_func_id) {
        Func* f = func_of_id(v.i);
        if (f && f->constexpr_kind == 3)
            fatal(loc, "a constant expression cannot retain the address of an immediate function");
    }
}

// [expr.const] Check the complete source object, including when the
// destination only sees a base, a scalar field, or an erased pointer.
void Parser::check_consteval_result(Type* dest, Expr* init, SrcLoc loc) {
    if (!meta_info_ || !init || in_runtime() || in_pattern_) return;
    bool ref = dest->kind == TypeKind::Ref;
    Type* t = ref ? dest->base : dest;
    if (t->is_vector() && consteval_only_type(t)) {
        if (ref && init->is_lvalue()) return;
        // An empty vector can still own storage after clear() or reserve().
        i64 capacity;
        if (init->kind == ExprKind::InitList ? !init->cargs().empty()
            : !constant_int(vec_word(materialize(init), HookId::vec_cap), &capacity) || capacity)
            fatal(loc, "a constexpr reflection vector cannot retain allocated storage");
        return;
    }
    if (init->kind == ExprKind::InitList && init->cargs().size() == 1 && (ref || t->is_ptr()))
        init = init->cargs()[0];
    if (!ref && (!t->is_ptr() || t->mem_of || !t->base || t->base->kind == TypeKind::Func)) return;
    if (!ref && init->kind == ExprKind::AddrOf && init->a->kind == ExprKind::Var) {
        Var* v = init->a->var;
        if (!v->global && !v->nttp && !v->is_temp && !v->at_ptr)
            fatal(loc, "pointer to an automatic object is not a constant expression");
    }
    if (consteval_only_type(dest)) return;
    ConstVal address = const_value(init, ref ? ConstVal::Address : ConstVal::Value);
    if (address.kind == ConstVal::Sym && address.var && consteval_only_type(address.var->ty))
        fatal(loc, ref ? "reference into an object of consteval-only type"
                       : "pointer into an object of consteval-only type");
}

void Parser::check_consteval_relocs(const Var* v, SrcLoc loc) {
    if (!meta_info_ || v->relocs.empty() || in_runtime() || in_pattern_ || consteval_only_type(v->ty)) return;
    for (const auto& r : v->relocs)
        if (r.target && consteval_only_type(r.target->ty))
            fatal(loc, "pointer or reference into an object of consteval-only type");
}

bool Parser::runtime_reflection(const Expr* e) const {
    if (!meta_info_ || !e || consteval_depth_ || (fn_ && fn_->constexpr_kind == 3) || unevaluated()) return false;
    // A library specialization over a consteval-only element is instantiated
    // by the evaluator. For CRTP view_interface::front the base is empty and
    // the deduced return type is only known from the return expression.
    // Its caller is still subject to the ordinary immediate-context checks.
    if (fn_ && in_runtime() && ((fn_->cls && consteval_only_type(fn_->cls))
        || consteval_only_type(fn_->ty) || consteval_only_type(e->ty))) return false;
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

void Parser::meta_typedef_name(Type* t, u32 name, usize from) {
    // [dcl.typedef] Only the first typedef for the unnamed class or enum
    // itself, in its defining declaration, supplies a linkage name.
    auto it = meta_type_sites_.find(Types::unqual(t));
    if (it == meta_type_sites_.end()) return;
    auto& site = it->second;
    if (!site.linkage_name && site.anonymous_at >= from && site.anonymous_at < pos_)
        site.linkage_name = name;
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
    if (item.kind == MetaKind::Variable && item.variable && !item.variable->global)
        meta_locals_.insert(item.variable);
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
    // In a reflect-expression the splice can qualify the reflected name.
    // It does not itself denote the operand of ^^. Keep the complete
    // spelling available if a nested type is followed by a declarator.
    usize qualifier = pos_;
    int prefix = qual_none;
    if (splice_at(is(Tok::KwTemplate))) {
        bool templated = accept(Tok::KwTemplate);
        MetaEntity m = reflection_splice();
        if (!templated && m.kind == MetaKind::Namespace) {
            expect(Tok::ColonColon);
            prefix = int(m.index);
        } else {
            Type* scope = !templated && m.kind == MetaKind::Type ? m.owner : nullptr;
            if (templated && m.kind == MetaKind::Template && m.tmpl->is_class && is(Tok::Lt))
                scope = instantiate_class(m.tmpl, parse_template_arg_list(m.tmpl));
            if (!scope || !(scope->is_struct() || scope->is_enum) || !is(Tok::ColonColon))
                fatal(loc, "expected a class, enumeration or namespace scope splice after '^^'");
            if (Expr* e = reflect_qualified_entity(scope, 0, loc)) return e;
            pos_ = qualifier;
            return reflect_entity({MetaKind::Type, type_name()}, loc);
        }
    }
    auto op = prefix == qual_none ? meta_name(0) : MetaName{};
    if (prefix != qual_none && meta_sym_ && prefix == meta_namespace_.value && is(Tok::Ident))
        op = {interner().name(peek().sym), 1};
    StringView meta = op.name;
    if (!meta.empty() && meta_sym_ && peek(op.length).kind != Tok::Lt)
        if (Expr* e = meta_query_identity(meta, loc)) {
            pos_ += op.length;
            return e;
        }
    if (meta.starts_with("op_") || (meta == "operators" && peek(op.length).kind == Tok::ColonColon)) {
        if (!has_meta_header(loc)) fatal(loc, "reflection types require <meta>");
        pos_ += op.length;
        return meta_operator_value(meta, loc, true);
    }
    usize last = 0;
    int ns = qual_chain(0, &last, prefix);
    if (is_ident(S_operator, last)) return reflect_free_operator(ns, last, loc);
    const Entry* entry = peek(last).kind == Tok::Ident ? lookup_q(ns, peek(last).sym) : nullptr;
    Type* cls = cur_class_ ? cur_class_ : fn_ && fn_->cls ? fn_->cls : body_class_;
    if (ns == qual_none && !last && cls && cls->is_class() && cls->sd) {
        if (is(Tok::Tilde) && peek(1).kind == Tok::Ident && peek(1).sym == cls->sd->name) {
            if (cls->sd->complete) reflect_specials(cls);
            if (Expr* e = reflect_class_entity(cls, S_dtor, loc)) {
                pos_ += 2;
                return e;
            }
        }
        if (is(Tok::Ident) && (!entry || !entry->depth || entry->member) && peek(1).kind != Tok::ColonColon) {
            u32 sym = peek().sym;
            if (Expr* e = reflect_member_template(cls, sym, 1, loc)) return e;
            if (!cls->sd->nested_named(sym) || (peek(1).kind != Tok::Star && peek(1).kind != Tok::Amp
                && peek(1).kind != Tok::AmpAmp && peek(1).kind != Tok::LBrack && peek(1).kind != Tok::LParen
                && peek(1).kind != Tok::KwConst && peek(1).kind != Tok::KwVolatile))
                if (Expr* e = reflect_class_entity(cls, sym, loc)) {
                    next();
                    return e;
                }
        }
    }
    if (!entry && peek(last).kind == Tok::Ident)
        if (Expr* c = reflect_concept_name(ns, last, loc)) return c;
    if (Expr* e = reflect_named_entity(entry, last, loc)) return e;
    if (entry && entry->kind == EntryKind::Namespace) {
        pos_ += last + 1;
        return reflect_entity({MetaKind::Namespace, void_type, usize(entry->value)}, loc);
    }
    if (entry && entry->kind == EntryKind::Template) {
        TemplateDef* td = static_cast<TemplateDef*>(entry->p);
        if (!td->is_class && !td->is_var && (td->next || td->plain))
            fatal(loc, "cannot reflect an unresolved overload set");
        if (peek(last + 1).kind != Tok::Lt) {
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
    if (prefix == qual_none ? !is_type_start(0) : !names_type(entry))
        fatal(loc, "expected a type or supported member after '^^'");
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
    if (prefix != qual_none) pos_ = qualifier;
    Type* type = type_name();
    usize index = pos_ == start + last + 1 && alias < 0 && alias >= -i64(meta_aliases_.size()) ? usize(-alias) : 0;
    // The header declares info as an alias. A type-id spelling decltype(^^T)
    // designates the unnamed fundamental type, even though its display name
    // is identical. Keep qualified names and using-declarations in agreement.
    if (meta == "info" && type == meta_info_ && pos_ == start + op.length) {
        u32 sym = toks_[pos_ - 1].sym;
        usize scope = usize(meta_namespace_.value);
        for (index = 0; index < meta_aliases_.size(); ++index)
            if (meta_aliases_[index].first == sym && meta_aliases_[index].second == scope) break;
        if (index == meta_aliases_.size()) meta_aliases_.push_back({sym, scope});
        ++index;
    }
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

// A dependent type splice is a non-deduced context. Only skip it when
// building the pattern. The concrete signature parses the complete operand.
bool Parser::dependent_splice_type() {
    usize end = closer(pos_);
    if (end < pos_ + 4 || end >= toks_.size() || toks_[end].kind != Tok::RBrack || toks_[end-1].kind != Tok::Colon)
        return false;
    for (usize k = pos_ + 2; k < end; ++k) {
        if (toks_[k].kind != Tok::Ident) continue;
        const Entry* v = lookup(toks_[k].sym);
        if (!v || !((v->kind == EntryKind::EnumConst && is_value_param(v->value))
            || (v->kind == EntryKind::Type && is_dependent(static_cast<Type*>(v->p))))) continue;
        pos_ = end + 1;
        for (;;) {
            if (is(Tok::Lt)) {
                usize after = angle_end(pos_);
                if (!after) fatal(peek().loc(), "expected template arguments after a splice");
                pos_ = after;
            }
            if (!is(Tok::ColonColon) || peek(1).kind != Tok::Ident) break;
            pos_ += 2;
        }
        return true;
    }
    return false;
}

Parser::MetaEntity Parser::reflection_splice() {
    ++reflection_queries_;
    expect(Tok::LBrack);
    expect(Tok::Colon);
    // The operand is a constant expression even in a runtime statement.
    // Allocate any query vectors in the evaluator and keep their cleanup
    // separate from temporaries in the surrounding expression.
    usize mark = temps_.size();
    Override saved_fn(fn_, fn_);
    Override on_demand(temp_fn_on_demand_, !fn_);
    Override constant(ice_, true);
    Expr* value = assignment();
    if (value->ty->is_class()) {
        init_reflection();
        if (Expr* converted = user_conversion(value, meta_info_)) value = converted;
    }
    auto m = reflected(value);
    if (temps_.size() > mark) temps_.resize(mark);
    expect(Tok::Colon);
    expect(Tok::RBrack);
    return m;
}

Expr* Parser::splice_value(Expr* object, Type** qualifier) {
    SrcLoc loc = peek().loc();
    // The lexer records '.template' and '->template' on the member operator.
    bool templated = pos_ && (object ? (toks_[pos_ - 1].suffix & SufTemplateNext) != 0
                                    : toks_[pos_ - 1].kind == Tok::KwTemplate);
    MetaEntity m = reflection_splice();
    if (templated != (m.kind == MetaKind::Template))
        fatal(loc, "the 'template' keyword is required only for a template splice");
    // A splice followed by :: starts a qualified name. Resolve its
    // terminal name via ordinary qualified lookup, including access checks.
    if (is(Tok::ColonColon) || (templated && m.tmpl->is_class && is(Tok::Lt))) {
        Type* scope = nullptr;
        if (m.kind == MetaKind::Type) scope = m.owner;
        else if (templated && m.tmpl->is_class && is(Tok::Lt))
            scope = instantiate_class(m.tmpl, parse_template_arg_list(m.tmpl));
        expect(Tok::ColonColon);
        if (object) {
            // Rejoin ordinary qualified member access, including the rule
            // that an explicitly qualified call suppresses virtual dispatch.
            if (!qualifier || !scope || !scope->is_class() || !object->ty->is_class()
                || (scope->sd != object->ty->sd && (!is_base_of(scope, object->ty, nullptr)
                    || base_subobjects(scope, object->ty) != 1 || !check_base_access(scope, object->ty, loc))))
                fatal(loc, "member scope splice requires this class or an unambiguous accessible base");
            *qualifier = Types::unqual(scope);
            return object;
        }
        if (m.kind == MetaKind::Namespace) {
            if (!is(Tok::Ident)) fatal(peek().loc(), "expected a name after a namespace splice");
            return primary_full(int(m.index));
        }
        if (!scope || (!scope->is_struct() && !scope->is_enum))
            fatal(loc, "scope splice requires a class, enumeration or namespace");
        if (Expr* q = qualified_member(scope, loc)) return q;
        if (Expr* m = no_qualified_member(scope, loc)) return m;
        fatal(peek().loc(), "expected a member of '{}' after scope splice", Types::display(scope));
    }
    if (templated) return splice_template(m.tmpl, object, loc);
    if (!object && (m.kind == MetaKind::Value || m.kind == MetaKind::Object)) return reflection_value(m, loc);
    if (Expr* e = entity_splice(m, object, loc)) return e;
    if (m.kind == MetaKind::Enumerator) {
        Expr* value = int_lit((*enum_scope(m.owner))[m.index].second, m.owner, loc);
        if (!object) return value;
        const EnumDef* d = enum_def(m.owner);
        if (!d || d->scoped || !d->cls || !object->ty->is_class()
            || (object->ty->sd != d->cls->sd && !is_base_of(d->cls, object->ty, nullptr)))
            fatal(loc, "enumerator is not a member of the object's class");
        return comma(object, value);
    }
    if (object && m.kind == MetaKind::Base) {
        // [expr.ref] converts to the relationship's owner first. A direct
        // base is selected by that edge, even if its type also occurs through
        // another path. Virtual bases need the most derived object's address.
        bool xv = object->xvalue || is_rvalue(object);
        u8 cv = (obj_const(object) ? Type::cv_const : 0) | (obj_vol(object) ? Type::cv_volatile : 0);
        object = splice_object(object, m.owner, loc);
        const BaseSpec& b = m.owner->sd->bases[m.index];
        Expr* result = nullptr;
        if (b.is_virtual) {
            for (const VBase& v : m.owner->sd->vbases)
                if (v.ty->sd == b.ty->sd) { result = vbase_lvalue(object, v); break; }
            if (!result) fatal(loc, "missing virtual base in reflected relationship");
        } else result = base_subobject(object, b);
        result->ty = Types::qual(b.ty, cv | object->ty->cv);
        return xv ? as_xvalue(result) : result;
    }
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
    return meta_offset_ = ty;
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
#include "front/reflection_exceptions.cpp"

bool Parser::meta_builtin(StringView n) const {
    if (reflection_trait(n) != ReflectionTrait::None || entity_result(n) || n.starts_with("op_")) return true;
    static constexpr StringView names[] = {
        "info", "access_context", "operators", "member_offset", "data_member_options", "exception", "reflection_range",
        "identifier_of", "display_string_of", "u8identifier_of", "u8display_string_of", "source_location_of",
        "symbol_of", "u8symbol_of", "operator_of", "type_of", "parent_of", "dealias", "template_of",
        "is_type", "is_type_alias", "is_nonstatic_data_member", "is_base", "is_enumerator", "is_bit_field",
        "has_identifier", "has_parent", "is_namespace", "has_template_arguments", "is_object", "is_value",
        "is_template", "is_class_template", "is_concept", "is_annotation", "is_alias_template", "is_data_member_spec",
        "is_variable_template", "is_function_template", "is_constructor_template", "is_conversion_function_template",
        "is_operator_function_template", "is_literal_operator_template", "is_accessible", "has_inaccessible_bases",
        "has_inaccessible_nonstatic_data_members", "has_inaccessible_subobjects",
        "current_class", "current_function", "current_namespace", "members_of", "nonstatic_data_members_of",
        "static_data_members_of", "subobjects_of", "bases_of", "enumerators_of", "size_of", "bit_size_of",
        "alignment_of", "offset_of", "extract", "substitute", "can_substitute", "template_arguments_of",
        "reflect_constant", "reflect_object", "reflect_function", "reflect_constant_array", "reflect_constant_string",
        "constant_of", "object_of", "data_member_spec", "define_aggregate", "annotations_of", "annotations_of_with_type"
    };
    return contains(names, n);
}

Expr* Parser::reflection_call() {
    SrcLoc loc = peek().loc();
    auto q = meta_name(0, true);
    StringView name = q.name;
    if (name.empty() || name == "reflection_range") return nullptr;
    ++reflection_queries_;
    if (!has_meta_header(loc)) fatal(loc, "reflection queries require <meta>");
    init_reflection();
    pos_ += q.length;
    if (!q.outer && !is(Tok::LParen) && !is(Tok::Lt) && !is(Tok::LBrace) && !is(Tok::ColonColon)
        && meta_query_identity(name, loc)) {
        auto it = meta_query_functions_.find(interner().intern(name));
        if (it != meta_query_functions_.end()) {
            if (!it->second->body) fatal(loc, "a current scope query requires a direct call");
            return fn_ref(it->second, loc);
        }
    }
    return reflection_builtin_call(name, q.outer, loc);
}

Expr* Parser::reflection_builtin_call(StringView name, bool outer, SrcLoc loc) {
    if (outer && name == "is_string_literal") return meta_string_literal(loc);
    if (name == "exception") return make_meta_exception(loc);
    if (Expr* r = reflection_promotion_call(name, outer, loc)) return r;
    if (name == "operators" || name.starts_with("op_")) return meta_operator_value(name, loc, false);
    if (name == "info")
        return is(Tok::LBrace) ? scalar_list_cast(meta_info_, initializer(), loc)
                               : scalar_functional_cast(meta_info_, parse_args(), loc);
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
    Expr* value = reflection_query(name, arg, ctx, result, loc);
    if (result != meta_range_) return value;
    // Reflection queries return independent, mutable vectors. Keep IDs
    // private to the evaluator and obey the usual allocation lifetime.
    Expr* vector = mk(ExprKind::Reflection, Types::vector(meta_info_), loc);
    vector->ival = interner().intern("#vector");
    vector->a = value;
    // The query returns its vector by value. Forwarding references and
    // views::all must own this temporary instead of borrowing its storage.
    Var* temp = prvalue_temp(vector->ty, loc);
    temp_dtor(temp);
    Expr* target = var_ref(temp, loc);
    return comma(bin(ExprKind::Assign, vector->ty, target, vector), var_ref(temp, loc));
}

void Parser::reflection_cleanup(Expr* e) {
    if (!fn_ || !exc_active_ || no_exc_check_) return;
    if (live_.size() > exc_boundary_) meta_unwind_[e] = exc_cleanup();
    if (!temps_.empty()) register_exc_temps(e);
}

Expr* Parser::reflection_query(StringView name, Expr* arg, Expr* aux, Type* result, SrcLoc loc) {
    i64 id, other = 0;
    if (fn_ && fn_->constexpr_kind != 3 && fn_->cls && fn_->cls->sd && fn_->cls->sd->is_closure
        && consteval_only_type(fn_->ty) && !unevaluated()) {
        fn_->constexpr_kind = 3;
        escalated_.insert(fn_);
    }
    bool immediate = fn_ && fn_->constexpr_kind == 3 && !ice_;
    // A later invocation can see additional declarations. Nested queries
    // must retain that dependency even when their first result was constant.
    bool late = immediate && (name == "is_complete_type" || name == "is_enumerable_type"
        || name == "annotations_of" || name == "annotations_of_with_type" || name == "variable_of"
        || arg->kind != ExprKind::Int || (aux && aux->kind != ExprKind::Int));
    // Access to a caller's local by reference needs a live interpreter
    // frame, even if the template argument itself is already a constant.
    if (fn_ && fn_->constexpr_kind == 3 && name == "extract" && result->kind == TypeKind::Ref
        && !meta_local_args_.empty() && constant_int(arg, &id) && id > 0 && u64(id) <= meta_entities_.size()) {
        const auto& m = meta_entities_[usize(id - 1)];
        if (m.kind == MetaKind::Variable && meta_local_args_.contains({fn_, m.variable})) late = true;
    }
    Expr* value = nullptr;
    String message;
    // Short-circuiting still checks the query's signature. Keep domain
    // errors on the typed expression until the evaluator visits this arm.
    bool inactive = meta_inactive_arm_ == meta_eval_scope();
    if (!late && !inactive && constant_int(arg, &id) && (!aux || constant_int(aux, &other))) {
        Override reporting(meta_failure_, immediate ? &message : nullptr);
        value = evaluate_reflection(name, id, other, result, loc);
    }
    if (!value || !message.empty()) {
        if (!inactive && (!fn_ || fn_->constexpr_kind != 3))
            fatal(loc, "a reflection query requires constant arguments or an immediate function");
        Expr* e = mk(ExprKind::Reflection, result, loc);
        e->ival = interner().intern(name);
        e->a = arg;
        e->b = aux;
        reflection_cleanup(e);
        if (name == "extract" && result->kind == TypeKind::Ref) {
            Expr* ref = un(ExprKind::Deref, Types::pointee(result), e);
            ref->xvalue = result->rref;
            return ref;
        }
        return e;
    }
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
    Expr* value = evaluate_reflection_raw(name, id, access, result, loc);
    if (lex_options.execution != ExecutionCharset::Utf8 && value && value->kind == ExprKind::Str &&
        (name == "identifier_of" || name == "display_string_of" || name == "symbol_of")) {
        String bytes;
        if (!encode_execution(lx_.strings[value->ival], bytes))
            return meta_failure(loc, "name cannot be represented in the ordinary literal encoding");
        return str_literal(bytes, loc);
    }
    return value;
}

Expr* Parser::evaluate_reflection_raw(StringView name, i64 id, i64 access, Type* result, SrcLoc loc) {
    if (name == "current_function") return meta_failure(loc, "current scope does not represent a function");
    if (name == "current_class") return meta_failure(loc, "current scope does not represent a class");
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
        Expr* text = name == "u8identifier_of" ? evaluate_reflection_raw("identifier_of", id, 0, result, loc)
                                               : str_literal(meta_display(id, loc), loc);
        if (name.starts_with("u8") && text->kind == ExprKind::Str) text->ty = Types::array(char8_type, text->ty->count);
        return text;
    }
    if (name == "source_location_of") return meta_location(id, result, loc);
    if (name == "symbol_of" || name == "u8symbol_of") return meta_operator_symbol(id, name == "u8symbol_of", loc);
    if (id == 0 && name == "dealias") return int_lit(0, meta_info_, loc);
    if (id == 0 && result == bool_type && !name.starts_with("has_inaccessible_"))
        return int_lit(name == "is_accessible", bool_type, loc);
    if (id <= 0 || u64(id) > meta_entities_.size()) return meta_failure(loc, "expected a valid reflection");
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
            || name == "bit_size_of") return meta_failure(loc, "'{}' does not apply to an annotation", name);
    }
    if (name == "is_data_member_spec") return int_lit(m.kind == MetaKind::DataSpec, bool_type, loc);
    if (m.kind == MetaKind::DataSpec) {
        const auto& spec = meta_member_options_[m.index];
        if (name == "type_of") return reflect_entity({MetaKind::Type, m.owner}, loc);
        if (name == "has_identifier") return int_lit(spec.name != 0, bool_type, loc);
        if (name == "identifier_of") {
            if (!spec.name) return meta_failure(loc, "unnamed data member specification");
            return str_literal(String(interner().name(spec.name)), loc);
        }
        if (name == "has_parent") return int_lit(0, bool_type, loc);
        if (name == "parent_of") return meta_failure(loc, "a data member specification has no parent");
        if (name == "is_bit_field") return int_lit(spec.width >= 0, bool_type, loc);
        if (spec.width >= 0) {
            if (name == "bit_size_of") return int_lit(spec.width, ulong_type, loc);
            if (name == "size_of" || name == "alignment_of") return meta_failure(loc, "bit-field has no byte size or alignment");
        }
        if (name == "alignment_of" && spec.alignment) return int_lit(spec.alignment, ulong_type, loc);
    }
    if (Expr* e = reflection_object_query(name, m, result, loc)) return e;
    if (Expr* e = reflection_specialization_query(name, m, loc)) return e;
    if (Expr* e = entity_query(name, m, access, loc)) return e;
    Type* t = m.kind == MetaKind::Type ? Types::unqual(m.owner) : m.owner;
    bool members = name == "nonstatic_data_members_of", bases = name == "bases_of";
    if (members || bases || name == "enumerators_of") {
        if (m.kind != MetaKind::Type) return meta_failure(loc, "'{}' requires a reflection of a type", name);
        Vec<Expr*> elements;
        if (members || bases) {
            if (access < 1 || u64(access) > meta_contexts_.size() + 2)
                fatal(loc, "expected a constant std::meta::access_context");
            complete_grown(t);
            if (!t->is_struct() || !t->sd || !t->sd->complete) return meta_failure(loc, "'{}' requires a complete class", name);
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
            const auto* values = reflection_type(t) || t == enum_open_ ? nullptr : enum_scope(t);
            if (!values) return meta_failure(loc, "'enumerators_of' requires a defined enumeration");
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
        if (!td) return meta_failure(loc, "'{}' requires a class template specialization", name);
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
            if (meta_sym_ && m.index == usize(meta_namespace_.value)) ns = usize(qual_std);
            else if (m.index != usize(qual_std)) ns = nss_[m.index].parent;
        } else if (m.kind == MetaKind::Template) ns = m.tmpl->runtime ? usize(qual_std) : m.tmpl->ns;
        else if (m.kind == MetaKind::Type && m.index) ns = meta_aliases_[m.index - 1].second;
        else if (t == meta_info_) {
            if (has) return pred(false);
            return meta_failure(loc, "the fundamental reflection type has no parent");
        }
        else if (!meta_builtin_type_name(t).empty()) ns = usize(meta_namespace_.value);
        else if (t->is_struct() && t->sd) {
            if (t->sd->is_closure && t->sd->closure_of && t->sd->closure_of != global_init_)
                return has ? pred(true) : reflect_entity(reflected_function(t->sd->closure_of), loc);
            if (t->sd->outer) return has ? pred(true) : reflect_entity({MetaKind::Type, t->sd->outer}, loc);
            ns = t->sd->ns;
            if (!ns && !t->sd->user_class) ns = usize(qual_std);
        } else if (const auto* def = enum_def(t)) {
            if (def->cls) return has ? pred(true) : reflect_entity({MetaKind::Type, def->cls}, loc);
            ns = def->ns;
        } else {
            if (has) return pred(false);
            return meta_failure(loc, "this reflection has no parent");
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
        if (m.kind == MetaKind::Namespace && m.index) {
            u32 sym = m.index == usize(qual_std) ? S_std : nss_[m.index].sym;
            if (sym) id = interner().name(sym);
        }
        else if (m.kind == MetaKind::Template) {
            if (!m.tmpl->is_ctor) id = meta_function_name(m.tmpl->name);
            if (id.starts_with("operator\"\"")) id.erase(0, 10);
            else if (id.starts_with("operator") && id.size() > 8 && !std::isalnum(u8(id[8])) && id[8] != '_')
                id.clear();
        }
        else if (m.kind == MetaKind::Type && m.index) {
            if (!m.tmpl) id = interner().name(meta_aliases_[m.index - 1].first);
        }
        else if (f && f->name) id = interner().name(f->name);
        else if (enumerator) id = interner().name(enumerator->first);
        else if (m.kind == MetaKind::Type && !m.owner->cv && !meta_builtin_type_name(t).empty()) {
            if (t != meta_info_) id = meta_builtin_type_name(t);
        }
        else if (m.kind == MetaKind::Type && !m.owner->cv && t->is_struct() && t->sd && t->sd->name && !t->sd->tmpl
                 && !t->sd->str_view && !t->sd->gnu_string && !t->is_string() && !t->sd->is_closure
                 && interner().name(t->sd->name) != "__anon_struct")
            id = last_name(interner().name(t->sd->name));
        else if (m.kind == MetaKind::Type && !m.owner->cv && t->is_enum && enum_def(t) && !enum_def(t)->anon)
            id = last_name(enum_def(t)->key);
        else if (m.kind == MetaKind::Type && !m.owner->cv) {
            auto it = meta_type_sites_.find(t);
            if (it != meta_type_sites_.end() && it->second.linkage_name)
                id = interner().name(it->second.linkage_name);
        }
        if (name == "has_identifier") return pred(!id.empty());
        if (id.empty()) return meta_failure(loc, "this reflection has no identifier");
        return str_literal(id, loc);
    }
    if (name == "type_of") {
        if (m.kind == MetaKind::Value) return reflect_entity({MetaKind::Type, t}, loc);
        if (!f && !b && !enumerator) return meta_failure(loc, "'type_of' requires a typed declaration");
        Type* type = f ? f->ty : b ? b->ty : t;
        // [dcl.enum] Before the closing brace an enumerator has its
        // provisional integer type. Its reflection still denotes the same
        // declaration after the enumeration is complete.
        if (enumerator && t == enum_open_) {
            if (enum_fixed_) type = enum_fixed_;
            else if (enum_provisional_ && m.index < enum_provisional_->size()) type = (*enum_provisional_)[m.index];
        }
        if (f && f->is_const) type = Types::qual(type, Type::cv_const);
        if (f && f->is_volatile) type = Types::qual(type, Type::cv_volatile);
        return reflect_entity({MetaKind::Type, type}, loc);
    }
    if (name == "offset_of") {
        if (!f && !b) return meta_failure(loc, "'offset_of' requires a member or base");
        // The layout stores the virtual base offset for a complete object
        // of the derived class. An abstract derived class has no such object.
        if (b && b->is_virtual && first_pure(t)) return meta_failure(loc, "a virtual base of an abstract class has no fixed offset");
        i64 bits = f ? i64(f->offset) * 8 + f->bit_offset : i64(b->offset) * 8;
        return int_lit(bits, long_type, loc);
    }
    if (name == "bit_size_of" || name == "size_of" || name == "alignment_of") {
        if (name == "alignment_of" && m.kind == MetaKind::Value)
            return meta_failure(loc, "alignment_of requires a type or object, not a value");
        Type* type = f ? f->ty : b ? b->ty : t;
        complete_grown(type);
        if (enumerator || !type->size) return meta_failure(loc, "expected a complete object type or subobject");
        if (name == "bit_size_of") return int_lit(f && f->bit_width ? f->bit_width : type->size * 8, ulong_type, loc);
        if (f && f->bit_width) return meta_failure(loc, "bit-field has no byte size or alignment");
        if (name == "size_of") return int_lit(type->size, ulong_type, loc);
        if (f && f->packed_align) return int_lit(f->packed_align, ulong_type, loc);
        return int_lit(f && f->align ? f->align : type->align, ulong_type, loc);
    }
    if (name == "extract") {
        if (!enumerator || !same_type(result, t)) return meta_failure(loc, "enumerator extraction requires its enumeration type");
        return int_lit(enumerator->second, t, loc);
    }
    fatal(loc, "unsupported std::meta query '{}'", name);
}

}
}
