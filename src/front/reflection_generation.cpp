// MIT License, see LICENSE
// Included by sema_reflection.cpp inside the parser namespace.

static bool meta_identifier(StringView name) {
    if (name.empty() || (name.front() >= '0' && name.front() <= '9')) return false;
    const char* end = name.data() + name.size();
    for (const char* p = name.data(); p < end;) {
        if (u8(*p) < 128) {
            if (!is_ident_char(*p++)) return false;
        } else {
            bool first = p == name.data();
            u32 cp = decode_utf8(p, end);
            if (cp == 0xfffd || ident_char_class(cp) < (first ? 2u : 1u)) return false;
        }
    }
    static constexpr StringView keywords[] = {
#define X(key, spelling) spelling,
        FTL_KEYWORDS(X)
#undef X
        "alignas", "alignof", "and", "and_eq", "asm", "bitand", "bitor", "catch", "char8_t",
        "char16_t", "char32_t", "compl", "concept", "consteval", "constinit", "const_cast",
        "co_await", "co_return", "co_yield", "decltype", "delete", "dynamic_cast", "explicit",
        "export", "friend", "mutable", "new", "not", "not_eq", "operator", "or", "or_eq",
        "private", "protected", "public", "reinterpret_cast", "requires", "static_assert",
        "static_cast", "this", "thread_local", "throw", "try", "typeid", "union", "virtual",
        "wchar_t", "xor", "xor_eq"
    };
    return !contains(keywords, name);
}

void Parser::meta_check_sequence(Expr*& seq) {
    Type* t = Types::unqual(unref(seq->ty));
    if (seq->kind == ExprKind::InitList) {
        for (Expr* item : seq->cargs())
            if (Types::unqual(item->ty) != meta_info_) fatal(item->loc, "expected a reflection");
        return;
    }
    if (t == meta_range_) return;
    if (t->is_vector() && Types::unqual(t->base) == meta_info_) return;
    if (t->kind == TypeKind::Array && t->count >= 0 && Types::unqual(t->base) == meta_info_) return;
    if (t->is_struct()) {
        complete_grown(t);
        const StructDef* sd = t->sd;
        if (sd->std_array && sd->bindings.size() == 2 && sd->bindings[0].second.ty
            && Types::unqual(sd->bindings[0].second.ty) == meta_info_ && sd->bindings[1].second.value >= 0
            && sd->fields.size() == 1 && !sd->fields[0].offset && sd->fields[0].ty->kind == TypeKind::Array
            && sd->fields[0].ty->count == sd->bindings[1].second.value) return;
        if ((is_init_list(t) || (sd->std_span && sd->bindings.size() == 2)) && sd->fields.size() == 2
            && sd->fields[0].ty->is_ptr() && Types::unqual(sd->fields[0].ty->base) == meta_info_) return;
        Type* elem = promotion_element(t);
        if (!t->is_vector() && (!elem || elem == meta_info_)) {
            Expr* span = reflection_static_array(seq, seq->loc, SIZE_MAX);
            if (promotion_element(span->ty) == meta_info_) {
                seq = span;
                return;
            }
        }
    }
    fatal(seq->loc, "expected a reflection sequence");
}

Expr* Parser::meta_generation_call(StringView name, Expr* arg, SrcLoc loc) {
    expect(Tok::Comma);
    Expr* e = mk(ExprKind::Reflection, meta_info_, loc);
    e->ival = interner().intern(name);
    e->a = arg;
    Expr* init = initializer();
    expect(Tok::RParen);
    // A definition is an effect of evaluation. Parsing a discarded
    // statement or an uncalled immediate function must not complete C.
    if (name == "define_aggregate") meta_check_sequence(init);
    else if (init->kind == ExprKind::InitList) init = meta_options_init(init);
    else if (Types::unqual(init->ty) != meta_options_type_) fatal(init->loc, "expected std::meta::data_member_options");
    e->b = init;
    return e;
}

Expr* Parser::meta_options_update(Expr* base) {
    SrcLoc loc = expect(Tok::Dot).loc();
    u32 key = expect(Tok::Ident).sym;
    expect(Tok::Assign);
    Expr* item = mk(ExprKind::Desig, void_type, loc);
    item->ival = key;
    item->a = initializer();
    Expr* list = mk(ExprKind::InitList, void_type, loc);
    list->args().push_back(item);
    if (!base->is_lvalue() || obj_const(base)) fatal(loc, "expected mutable data member options");
    Expr* pre = nullptr;
    base = bind_once(base, pre, loc);
    Expr* update = assign(base, meta_options_init(list, base));
    return pre ? comma(pre, update) : update;
}

Expr* Parser::meta_options_init(Expr* init, Expr* base) {
    SrcLoc loc = init->loc;
    // Keep option expressions in source order until the immediate invocation.
    // An identifier or its annotations can depend on a consteval parameter.
    Expr* opts = mk(ExprKind::InitList, meta_range_, loc);
    Vec<Expr*> args;
    int next_option = 0;
    bool designated = !init->cargs().empty() && init->cargs().front()->kind == ExprKind::Desig;
    for (Expr* item : init->cargs()) {
        if (designated != (item->kind == ExprKind::Desig)) fatal(item->loc, "mixed data member option initializers");
        if (designated) {
            StringView key = interner().name(u32(item->ival));
            int k = key == "name" ? 0 : key == "alignment" ? 1 : key == "bit_width" ? 2
                : key == "no_unique_address" ? 3 : key == "annotations" ? 4 : -1;
            if (k < next_option) fatal(loc, "invalid or out-of-order data member option '{}'", key);
            next_option = k;
            item = item->a;
        }
        if (next_option > 4) fatal(loc, "too many data member options");
        if (next_option < 4 && item->kind == ExprKind::InitList && item->cargs().size() == 1)
            item = item->cargs().front();
        Type* t = unref(item->ty);
        if (next_option == 4) meta_check_sequence(item);
        else if (item->kind == ExprKind::InitList) {
            if (!item->cargs().empty()) fatal(item->loc, "invalid data member option");
        } else if (next_option == 0) {
            if (t->is_string() || (t->is_struct() && t->sd->gnu_string)) {
                u32 sym = interner().intern("string_view");
                need_decl(sym);
                t = typedef_named(sym);
                if (!t || !is_str_view(t)) fatal(loc, "std::string_view is unavailable");
                Vec<Expr*> text{item};
                item = finish_class_cast(t, text, nullptr, false, item->loc);
            }
            if (!is_str_view(t) && !((t->kind == TypeKind::Array || t->is_ptr()) && t->base && t->base->size == 1
                 && (Types::unqual(t->base) == char_type || Types::unqual(t->base) == char8_type)))
                fatal(item->loc, "expected a constant member name");
        } else if (next_option < 4 && (!t->is_integer() || scoped_enum(t)))
            fatal(item->loc, "invalid data member option");
        else if (!base && next_option == 3) brace_narrowing(item, bool_type);
        opts->ival |= 1 << next_option;
        args.push_back(item);
        ++next_option;
    }
    opts->set_args(std::move(args));
    Expr* e = mk(ExprKind::Reflection, meta_options_type_, loc);
    e->ival = interner().intern("#member_options");
    e->a = opts;
    e->b = base;
    return e;
}

i64 Parser::meta_intern_options(MetaMemberOptions opts) {
    usize k = 0;
    for (; k < meta_member_options_.size(); ++k) {
        const auto& o = meta_member_options_[k];
        if (o.name == opts.name && o.alignment == opts.alignment && o.width == opts.width
            && o.no_unique == opts.no_unique && o.annotations == opts.annotations) break;
    }
    if (k == meta_member_options_.size()) meta_member_options_.push_back(std::move(opts));
    return i64(k);
}

Expr* Parser::meta_member_spec(MetaEntity m, i64 index, SrcLoc loc) {
    Type* t = m.owner;
    if (m.kind != MetaKind::Type || t->kind == TypeKind::Void || t->kind == TypeKind::Func)
        fatal(loc, "data_member_spec requires an object or reference type");
    if (index < 0 || u64(index) >= meta_member_options_.size()) fatal(loc, "invalid data member options");
    const MetaMemberOptions& o = meta_member_options_[usize(index)];
    if (!o.name && (o.width < 0 || !o.annotations.empty()))
        fatal(loc, "an unnamed data member must be an unannotated bit-field");
    if (o.width >= 0 && (!t->is_integer() || o.alignment || o.no_unique || (!o.width && o.name) || (!o.name && t->cv)))
        fatal(loc, "invalid bit-field data member specification");
    if (o.alignment && o.alignment < t->align) fatal(loc, "member alignment is weaker than its natural alignment");
    return reflect_entity({MetaKind::DataSpec, t, usize(index)}, loc);
}

i64 Parser::meta_define_aggregate(i64 id, const Vec<i64>& specs, SrcLoc loc) {
    if (id <= 0 || u64(id) > meta_entities_.size()) fatal(loc, "expected a class reflection");
    MetaEntity m = meta_entities_[usize(id - 1)];
    Type* t = m.owner;
    if (m.kind != MetaKind::Type || m.index || !t->is_class() || !t->sd || t->cv || t->sd->complete
        || contains(defining_, t->sd))
        fatal(loc, "define_aggregate requires an incomplete, cv-unqualified class");
    UnorderedSet<u32> names;
    Vec<Pair<Type*, MetaMemberOptions>> fields;
    for (i64 key : specs) {
        if (key <= 0 || u64(key) > meta_entities_.size() || meta_entities_[usize(key - 1)].kind != MetaKind::DataSpec)
            fatal(loc, "define_aggregate requires data member specifications");
        MetaEntity member = meta_entities_[usize(key - 1)];
        Type* ft = member.owner;
        MetaMemberOptions opt = meta_member_options_[member.index];
        if (Types::unqual(ft) == t) fatal(loc, "incomplete type in generated data member");
        complete_grown(ft);
        if (ft->kind != TypeKind::Ref && (!ft->size || (ft->is_struct() && !ft->sd->complete)))
            fatal(loc, "incomplete type in generated data member");
        if (opt.name && opt.name != sym_placeholder_ && !names.insert(opt.name).second)
            fatal(loc, "duplicate member '{}'", interner().name(opt.name));
        fields.push_back({ft, std::move(opt)});
    }

    // Bind types directly to private aliases. Reusing class_body preserves
    // normal layout, bit-field allocation, special members and destruction.
    if (t->sd->lazy) {
        // The injected definition specializes the template. Its primary body
        // must no longer be available for on-demand instantiation.
        auto it = lazy_insts_.find(t);
        if (it == lazy_insts_.end() || it->second.owner || it->second.td->runtime)
            fatal(loc, "invalid class specialization for define_aggregate");
        lazy_insts_.erase(it);
        t->sd->lazy = false;
    }
    SavedState saved = save();
    push_scope();
    cur_ns_ = t->sd->ns;
    fn_ = nullptr;
    cur_class_ = nullptr;
    this_var_ = nullptr;
    Vec<Token> tk;
    auto emit = [&](Tok kind, i64 value = 0) {
        Token token{};
        token.kind = kind;
        token.line = loc.line;
        token.col = loc.col;
        token.ival = value;
        tk.push_back(token);
    };
    emit(Tok::KwStruct);
    emit(Tok::Ident, t->sd->name);
    emit(Tok::LBrace);
    for (usize k = 0; k < fields.size(); ++k) {
        auto& [ft, opt] = fields[k];
        if (opt.no_unique) emit(Tok::Ident, S___ftl_no_unique_address);
        if (opt.alignment) {
            emit(Tok::Ident, S_alignas);
            emit(Tok::LParen);
            emit(Tok::IntLit, opt.alignment);
            emit(Tok::RParen);
        }
        u32 alias = interner().intern("__ftl$member_type" + std::to_string(k));
        declare(alias, EntryKind::Type, ft, 0, loc);
        emit(Tok::Ident, alias);
        if (opt.name) emit(Tok::Ident, opt.name);
        if (opt.width >= 0) {
            emit(Tok::Colon);
            emit(Tok::IntLit, opt.width);
        }
        emit(Tok::Semi);
    }
    emit(Tok::RBrace);
    pos_ = push_synthetic(tk) + 2;
    class_body(t, t->sd->name);
    pop_scope();
    restore(saved);
    usize member = 0;
    for (const auto& field : fields) {
        const auto& opt = field.second;
        if (!opt.name) continue;
        if (!opt.annotations.empty()) {
            i64 subject = reflect_entity({MetaKind::Member, t, member}, loc)->ival;
            for (i64 value : opt.annotations)
                meta_annotations_[subject].push_back(meta_make_annotation(value, loc));
        }
        ++member;
    }
    return id;
}
