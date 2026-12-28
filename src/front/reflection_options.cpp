// MIT License, see LICENSE
// Included inside ConstEval. Resolve all views while their storage is alive.
    Vec<i64> meta_sequence(Expr* seq) {
        Vec<i64> items;
        if (!ok) return items;
        if (seq->kind == ExprKind::InitList) {
            for (Expr* arg : seq->cargs()) {
                items.push_back(eval(arg));
                if (!ok) break;
            }
        } else if (Types::unqual(seq->ty) != p->meta_range_) {
            Type* t = Parser::unref(seq->ty);
            i64 base = seq->is_lvalue() ? addr(seq) : eval(seq);
            i64 count;
            if (t->kind == TypeKind::Array) count = t->count;
            else if (t->is_vector()) {
                count = load(base + p->vec_off(HookId::vec_size), Types::long_type);
                base = load(base + p->vec_off(HookId::vec_data), Types::char_ptr_type);
            }
            else if (t->sd->std_array) count = t->sd->bindings[1].second.value;
            else {
                const auto& fields = t->sd->fields;
                i64 extent = t->sd->std_span ? t->sd->bindings[1].second.value : -1;
                count = extent < 0 ? load(base + fields[1].offset, fields[1].ty) : extent;
                base = load(base + fields[0].offset, fields[0].ty);
            }
            if (count < 0 || u64(count) > eval_max_block_bytes / p->meta_info_->size)
                return hard_fail(), items;
            for (i64 k = 0; ok && k < count; ++k)
                items.push_back(load(base + k * p->meta_info_->size, p->meta_info_));
        } else {
            i64 id = eval(seq);
            if (!ok || id <= 0 || u64(id) > p->meta_ranges_.size()) return hard_fail(), items;
            for (Expr* arg : p->meta_ranges_[usize(id - 1)]) items.push_back(arg->ival);
        }
        return items;
    }

    u32 meta_field_name(Expr* e, bool& keyword) {
        keyword = false;
        i64 value = eval(e);
        if (!ok) return 0;
        Type* t = Parser::unref(e->ty);
        i64 ptr = value, n = 0;
        if (Parser::is_str_view(t)) {
            const auto& fields = t->sd->fields;
            if (fields.size() != 2) return hard_fail(), 0;
            ptr = load(value + fields[0].offset, fields[0].ty);
            n = load(value + fields[1].offset, fields[1].ty);
            if (!ok || n < 0) return hard_fail(), 0;
        } else {
            while (const u8* q = at(ptr + n, 1, false)) {
                if (!*q) break;
                ++n;
            }
        }
        if (!ok) return 0;
        if (!n) return 0;
        const u8* bytes = at(ptr, usize(n), false);
        if (!bytes) return 0;
        StringView id(reinterpret_cast<const char*>(bytes), usize(n));
        String decoded;
        Type* element = Parser::is_str_view(t) ? t->sd->fields[0].ty->base : t->base;
        if (lex_options.execution != ExecutionCharset::Utf8 && element && Types::unqual(element) == Types::char_type) {
            decoded = execution_to_utf8(id);
            id = decoded;
        }
        return meta_identifier(id, keyword) ? interner().intern(id) : 0;
    }

    i64 meta_options(Expr* e, i64 base) {
        if (!ok || base < 0 || u64(base) >= p->meta_member_options_.size()) return hard_fail(), 0;
        Parser::MetaMemberOptions opts = p->meta_member_options_[usize(base)];
        usize k = 0;
        for (int i = 0; ok && i < 5; ++i) {
            if (!(e->ival & (1 << i))) continue;
            Expr* item = e->cargs()[k++];
            if (i < 4 && item->kind == ExprKind::InitList) {
                if (i == 0) { opts.name = 0; opts.bad_name = opts.keyword = false; }
                if (i == 1) { opts.alignment = 0; opts.bad_alignment = false; }
                if (i == 2) { opts.width = -1; opts.bad_width = false; }
                if (i == 3) opts.no_unique = false;
            } else if (i == 0) {
                opts.name = meta_field_name(item, opts.keyword);
                opts.bad_name = !opts.name;
            } else if (i == 4) opts.annotations = meta_sequence(item);
            else {
                i64 n = eval(item);
                if (!ok) return 0;
                if (i == 1) {
                    opts.bad_alignment = n < 1 || n > INT32_MAX || (n & (n - 1));
                    opts.alignment = u32(n);
                } else if (i == 2) {
                    opts.bad_width = n < 0 || n > INT32_MAX;
                    opts.width = n;
                } else opts.no_unique = n != 0;
            }
        }
        return ok ? p->meta_intern_options(std::move(opts)) : 0;
    }

    i64 meta_member_spec(Expr* e, i64 type, i64 index) {
        using Kind = Parser::MetaKind;
        auto reject = [&](const char* reason) { return throw_meta_exception(e, "data_member_spec", reason); };
        if (type <= 0 || u64(type) > p->meta_entities_.size()) return reject("expected a valid reflection");
        auto subject = p->meta_entities_[usize(type - 1)];
        Type* t = subject.owner;
        if (subject.kind != Kind::Type || t->kind == TypeKind::Void || t->kind == TypeKind::Func)
            return reject("data_member_spec requires an object or reference type");
        if (index < 0 || u64(index) >= p->meta_member_options_.size()) return hard_fail(), 0;
        auto o = p->meta_member_options_[usize(index)];
        if (o.bad_name) return reject(o.keyword ? "name is a keyword" : "invalid member identifier");
        if (o.bad_alignment) return reject("invalid member alignment");
        if (o.bad_width) return reject("invalid member bit width");
        if (!o.name && (o.width < 0 || !o.annotations.empty()))
            return reject("an unnamed data member must be an unannotated bit-field");
        if (o.width >= 0 && (!t->is_integer() || o.alignment || o.no_unique || (!o.width && o.name) || (!o.name && t->cv)))
            return reject("invalid bit-field data member specification");
        if (o.alignment && o.alignment < t->align) return reject("member alignment is weaker than its natural alignment");

        // The options store reflections. Read the values only when the
        // description is requested and its other constraints are satisfied.
        for (i64& id : o.annotations) {
            if (id <= 0 || u64(id) > p->meta_entities_.size())
                return reject("invalid annotation reflection");
            auto m = p->meta_entities_[usize(id - 1)];
            if (m.kind == Kind::Annotation) { id = m.value; continue; }
            if (m.kind == Kind::Value) continue;
            if (m.kind != Kind::Enumerator && ((m.kind != Kind::Variable && m.kind != Kind::Object) || !m.variable
                || m.variable->ty->kind == TypeKind::Array || m.variable->ty->kind == TypeKind::Ref))
                return reject("expected a reflection of a non-array object");
            if (Var* v = m.variable; v && v->global && !v->const_init && !v->const_agg && !v->is_const)
                return hard_fail(), 0;
            Expr* arg = p->int_lit(id, p->meta_info_, e->loc);
            Expr* query = p->defer_reflection("constant_of", arg, e->loc);
            id = eval(query);
            // An exception escaping constant_of is a domain error of the
            // enclosing specification. Preserve failures of constant evaluation.
            if (!ok && pending_exception.type) {
                ok = true;
                finish_exception(exchange(pending_exception, Exception{}));
                if (ok) return reject("invalid annotation constant");
            }
            if (!ok) return 0;
        }
        if (!o.annotations.empty()) index = p->meta_intern_options(std::move(o));
        return p->reflect_entity({Kind::DataSpec, t, usize(index)}, e->loc)->ival;
    }
