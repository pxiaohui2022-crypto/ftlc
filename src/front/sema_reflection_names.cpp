// MIT License, see LICENSE
// Included by sema_reflection.cpp within the parser namespace.

Expr* Parser::reflect_concept_name(int ns, usize last, SrcLoc loc) {
    u32 sym = peek(last).sym;
    if (!is_concept_sym(sym) || peek(last + 1).kind == Tok::Lt) return nullptr;
    ConceptDef* cd = concept_named(sym, pos_ + last);
    if (!cd || !cd->td) return nullptr;
    // concept_named also supports speculative constraint lookup. Do not
    // reflect a declaration from an unrelated namespace on a failed lookup.
    if (ns >= 0 && ns_effective(cd->ns) != ns_effective(u32(ns))
        && ns_effective(cd->td->ns) != ns_effective(u32(ns))) return nullptr;
    if (ns == qual_none && ns_rank(cd->ns) < 0) return nullptr;
    if (ns == qual_std && !cd->td->runtime) return nullptr;
    meta_concepts_.insert(cd->td);
    pos_ += last + 1;
    return reflect_entity({MetaKind::Template, void_type, 0, cd->td}, loc);
}

Expr* Parser::meta_string_literal(SrcLoc loc) {
    if (!has_meta_header(loc)) fatal(loc, "std::is_string_literal requires <meta>");
    expect(Tok::LParen);
    Expr* arg = rvalue(assignment());
    expect(Tok::RParen);
    Type* t = arg->ty;
    Type* elem = t->is_ptr() && !t->mem_of && !t->nullp ? Types::unqual(t->base) : nullptr;
    if ((elem != char_type && elem != wchar_type && elem != char8_type && elem != char16_type && elem != char32_type)
        || (Types::pointee_cv(t) & Type::cv_volatile))
        fatal(loc, "std::is_string_literal requires a character pointer");
    Expr* query = mk(ExprKind::Reflection, bool_type, loc);
    query->a = arg;
    query->ival = interner().intern("#is_string_literal");
    if (fn_ && fn_->constexpr_kind == 3) return query;
    i64 value;
    if (!const_eval(query, &value)) fatal(loc, "std::is_string_literal requires a constant expression");
    return int_lit(value, bool_type, loc);
}

Type* Parser::meta_text_type(bool utf8, SrcLoc loc) {
    u32 sym = interner().intern(utf8 ? "u8string_view" : "string_view");
    need_decl(sym);
    Type* view = typedef_named(sym);
    if (!view || !view->is_struct()) fatal(loc, "the requested string view is unavailable");
    complete_grown(view);
    return view;
}

StringView Parser::meta_builtin_type_name(Type* t) const {
    if (t == meta_info_) return "info";
    if (t == meta_access_) return "access_context";
    if (t == meta_options_type_) return "data_member_options";
    if (t == meta_operators_) return "operators";
    if (t == meta_offset_) return "member_offset";
    if (t == meta_exception_) return "exception";
    return {};
}

SrcLoc Parser::meta_name_site(u32 sym, usize from, usize to) {
    if (from >= toks_.size()) return {};
    StringView name = sym ? last_name(interner().name(sym)) : StringView();
    for (usize i = from; sym && i < to && i < toks_.size(); ++i) {
        const auto& tok = toks_[i];
        if (tok.kind == Tok::Ident && (tok.sym == sym || interner().name(tok.sym) == name)) return tok.loc();
        if (tok.kind == Tok::Semi || tok.kind == Tok::LBrace || tok.kind == Tok::LazyBody) break;
    }
    return toks_[from].loc();
}

SrcLoc Parser::meta_entity_site(MetaEntity m) {
    switch (m.kind) {
        case MetaKind::Type:
            if (m.tmpl && m.tmpl->is_alias) return meta_entity_site({MetaKind::Template, void_type, 0, m.tmpl});
            if (m.index) return meta_alias_sites_[m.index];
            if (!m.owner->is_struct() && !m.owner->is_enum) return {};
            if (m.owner->is_struct() && m.owner->sd && m.owner->sd->tmpl
                && !meta_type_sites_[Types::unqual(m.owner)].name.line)
                return meta_entity_site({MetaKind::Template, void_type, 0, m.owner->sd->tmpl});
            return meta_type_sites_[Types::unqual(m.owner)].name;
        case MetaKind::Enumerator:
        case MetaKind::Member:
        case MetaKind::Base: {
            auto& sites = meta_type_sites_[m.owner];
            const auto& list = m.kind == MetaKind::Base ? sites.bases : sites.members;
            return m.index < list.size() ? list[m.index] : SrcLoc{};
        }
        case MetaKind::UnnamedBitField: return meta_unnamed_[m.index].loc;
        case MetaKind::Annotation: return meta_annotation_locations_[m.index - 1];
        case MetaKind::Namespace:
            if (m.value) return meta_ns_alias_sites_[usize(m.value)];
            return m.index && m.index < nss_.size() ? nss_[m.index].loc : SrcLoc{};
        case MetaKind::Function: {
            if (m.function->implicit && m.function->cls) return meta_type_sites_[m.function->cls].name;
            if (!m.function->cls && m.function->def_loc.line) return m.function->def_loc;
            SrcLoc site = meta_function_sites_[m.function].name;
            return site.line ? site : m.function->loc;
        }
        case MetaKind::Parameter: {
            if (m.function->def_loc.line)
                if (Var* v = reflected_parameter(m.function, m.index); v && v->loc.line) return v->loc;
            const auto& params = meta_function_sites_[m.function].members;
            return m.index < params.size() ? params[m.index] : SrcLoc{};
        }
        case MetaKind::Template:
            if (!m.tmpl->pos || m.tmpl->runtime) return {};
            if (m.tmpl->is_alias && m.tmpl->pos >= 2 && m.tmpl->pos < toks_.size()
                && toks_[m.tmpl->pos - 1].kind == Tok::Assign) return toks_[m.tmpl->pos - 2].loc();
            return meta_name_site(m.tmpl->name, m.tmpl->pos, m.tmpl->body_pos ? m.tmpl->body_pos : toks_.size());
        case MetaKind::Variable:
        case MetaKind::StructuredBinding: return m.variable->loc;
        default: return {};
    }
}

Expr* Parser::meta_location(i64 id, Type* result, SrcLoc loc) {
    if (id < 0 || u64(id) > meta_entities_.size()) fatal(loc, "expected a valid reflection");
    SrcLoc at = id ? meta_entity_site(meta_entities_[usize(id - 1)]) : SrcLoc{};
    String file, function;
    u32 line = 0;
    if (at.line) {
        line = presumed_line_file(at, &file);
        if (fn_ && fn_ != global_init_) function = pretty_name(fn_);
    }
    Expr* init = mk(ExprKind::InitList, result, loc);
    init->args().push_back(execution_literal(file, loc));
    init->args().push_back(execution_literal(function, loc));
    init->args().push_back(int_lit(line, uint_type, loc));
    init->args().push_back(int_lit(at.col, uint_type, loc));
    return init;
}

String Parser::meta_display_function(Func* f) {
    if (!f->implicit) {
        deduce_ret_now(f);
        String signature = pretty_name(f);
        if (!f->cls && f->ns) {
            String prefix = ns_prefix(f->ns);
            String name(interner().name(f->name));
            usize k = signature.find(name + "(");
            if (k != String::npos && !name.starts_with(prefix)) signature.insert(k, prefix);
        }
        if (has_op_co_await_ && !signature.empty()) {
            u32 sym = f->cls ? f->method : f->name;
            StringView internal = last_name(interner().name(sym));
            StringView spelling = meta_function_name(sym);
            if (spelling != internal) {
                usize at = signature.find(internal);
                if (at != String::npos) signature.replace(at, internal.size(), spelling);
            }
        }
        if (!signature.empty()) return signature;
    }
    // The semantic declarations of implicitly declared special members do
    // not have a mangled code-generation name or an emitted body.
    String cls = f->cls ? Types::gxx_display(f->cls) : String();
    String fn = f->is_ctor ? String(last_name(cls)) : f->method == S_dtor ? "~" + String(last_name(cls))
                : String(interner().name(f->method ? f->method : f->name));
    String s;
    if (f->defaulted && f->cls && f->cls->sd->vbases.empty() && !entity_deleted(f)) s = "constexpr ";
    if (!f->is_ctor && f->method != S_dtor) s += Types::gxx_display(f->ty->base) + " ";
    s += (cls.empty() ? ns_prefix(f->ns) : cls + "::") + fn + "(";
    for (usize i = f->hidden; i < f->ty->params.size(); ++i) {
        if (i != f->hidden) s += ", ";
        s += Types::gxx_display(f->ty->params[i]);
    }
    return s + ")";
}

String Parser::meta_display_template(TemplateDef* td) {
    String s = "template<";
    for (usize i = 0; i < td->params.size(); ++i) {
        const TParamDef& p = td->params[i];
        if (i) s += ", ";
        if (p.is_template) s += "template<...> class";
        else if (p.is_type) s += "class";
        else s += p.int_ty ? Types::gxx_display(p.int_ty) : "auto";
        if (p.is_pack) s += "...";
        if (p.sym) s += " " + String(interner().name(p.sym));
    }
    s += "> ";
    if (meta_concepts_.contains(td)) s += "concept ";
    else if (td->is_alias) s += "using ";
    else if (td->is_class) s += "struct ";
    s += td->owner ? Types::gxx_display(td->owner) + "::" : td->runtime ? "std::" : ns_prefix(td->ns);
    s += meta_function_name(td->name);
    return s;
}

String Parser::meta_display_value(MetaEntity m) {
    Type* ty = m.owner;
    if (ty->is_float()) {
        f64 value;
        std::memcpy(&value, &m.value, sizeof value);
        char buf[64];
        std::snprintf(buf, sizeof buf, "%.*g", ty->kind == TypeKind::Float ? 9 : 17, value);
        return String(buf);
    }
    if (m.variable) return "&" + String(interner().name(m.variable->name));
    if (ty->is_ptr() && !m.value) return "nullptr";
    if (ty->is_ptr() && ty->base && ty->base->kind == TypeKind::Func && !ty->mem_of)
        if (Func* f = func_of_id(m.value)) return "&" + String(interner().name(f->name));
    TArg a{nullptr, m.value};
    a.vty = ty;
    return targ_value_text(a, ty, 0, nullptr);
}

String Parser::meta_display(i64 id, SrcLoc loc) {
    if (!id) return "<null reflection>";
    if (id < 0 || u64(id) > meta_entities_.size()) fatal(loc, "expected a valid reflection");
    MetaEntity m = meta_entities_[usize(id - 1)];
    // Diagnostic aliases depend on the most recent token at the use site.
    // Reflection names instead come from the represented declaration.
    Override canonical(alias_ok_, false);
    auto prefix = [&](usize ns) {
        if (meta_sym_ && ns == usize(meta_namespace_.value)) return String("std::meta::");
        if (ns == usize(qual_std)) return String("std::");
        // Internal namespace keys contain unique numeric IDs. Display the
        // enclosing scopes without exposing those implementation details.
        String s;
        for (; ns && ns < nss_.size(); ns = nss_[ns].parent) {
            u32 sym = nss_[ns].sym;
            s = (sym ? String(interner().name(sym)) : String("{anonymous}")) + "::" + s;
        }
        return s;
    };
    switch (m.kind) {
        case MetaKind::Type: {
            StringView builtin = meta_builtin_type_name(Types::unqual(m.owner));
            String spelling;
            if (!builtin.empty()) {
                if (m.owner->cv & Type::cv_const) spelling += "const ";
                if (m.owner->cv & Type::cv_volatile) spelling += "volatile ";
                spelling += "std::meta::";
                spelling += builtin;
            } else if (m.owner->is_struct() && m.owner->sd && m.owner->sd->str_view && !m.owner->cv)
                spelling = "std::basic_string_view<char>";
            else spelling = Types::gxx_display(m.owner);
            if (!m.index) return spelling;
            auto [sym, ns] = meta_aliases_[m.index - 1];
            Type* cls = entity_class(m);
            String alias = (cls ? Types::gxx_display(cls) + "::" : prefix(ns)) + String(interner().name(sym));
            return alias == spelling ? alias : alias + " {aka " + spelling + "}";
        }
        case MetaKind::Namespace: {
            if (m.value) {
                auto [sym, ns] = meta_namespace_aliases_[usize(m.value - 1)];
                return prefix(ns) + String(interner().name(sym));
            }
            if (!m.index) return "::";
            String s = prefix(m.index);
            s.resize(s.size() - 2);
            return s;
        }
        case MetaKind::Template: return meta_display_template(m.tmpl);
        case MetaKind::Value: return meta_display_value(m);
        case MetaKind::Object: {
            String s(interner().name(m.variable->name));
            u64 offset = u64(m.value);
            for (Type* t = m.variable->ty; t->kind == TypeKind::Array && t->base->size; t = t->base) {
                if (!offset && same_type(Types::unqual(t), Types::unqual(m.owner))) break;
                s += "[" + std::to_string(offset / t->base->size) + "]";
                offset %= t->base->size;
            }
            return s;
        }
        case MetaKind::Member: {
            const Field& field = m.owner->sd->fields[m.index];
            return Types::gxx_display(m.owner) + "::" + String(interner().name(field.name));
        }
        case MetaKind::UnnamedBitField: return Types::gxx_display(m.owner) + "::<unnamed bit-field>";
        case MetaKind::Base:
            return Types::gxx_display(m.owner) + ": " + Types::gxx_display(m.owner->sd->bases[m.index].ty);
        case MetaKind::Enumerator: {
            String scope = Types::gxx_display(m.owner);
            if (scoped_enum(m.owner)) scope += "::";
            else {
                usize end = scope.rfind("::");
                scope.resize(end == String::npos ? 0 : end + 2);
            }
            return scope + String(interner().name((*enum_scope(m.owner))[m.index].first));
        }
        case MetaKind::Function: return meta_display_function(m.function);
        case MetaKind::Variable:
        case MetaKind::StructuredBinding: {
            String s = m.owner != void_type ? Types::gxx_display(m.owner) + "::" : prefix(m.index);
            if (auto it = meta_local_names_.find(m.variable); it != meta_local_names_.end())
                return s + String(interner().name(it->second));
            return s + String(last_name(interner().name(m.variable->name)));
        }
        case MetaKind::Parameter: {
            String s = "<parameter ";
            if (entity_query("has_identifier", m, 0, loc)->ival) {
                Expr* name = entity_query("identifier_of", m, 0, loc);
                s += lx_.strings[usize(name->ival)];
            } else s = "<unnamed parameter " + std::to_string(m.index + 1);
            return s + " of " + meta_display_function(m.function) + ">";
        }
        case MetaKind::DataSpec: {
            const auto& opts = meta_member_options_[m.index];
            String s = "(" + Types::gxx_display(m.owner) + ", ";
            if (opts.name) s += interner().name(opts.name);
            s += ", ";
            if (opts.alignment) s += std::to_string(opts.alignment);
            s += ", ";
            if (opts.width >= 0) s += std::to_string(opts.width);
            s += opts.no_unique ? ", true, {" : ", false, {";
            for (usize i = 0; i < opts.annotations.size(); ++i) {
                if (i) s += ", ";
                s += meta_display(opts.annotations[i], loc);
            }
            return s + "})";
        }
        case MetaKind::Annotation: return "[[=" + meta_display(m.value, loc) + "]]";
    }
    fatal(loc, "no display spelling for this reflection");
}
