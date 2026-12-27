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

    u32 meta_field_name(Expr* e) {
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
        if (!n) fatal(e->loc, "empty member identifier");
        const u8* bytes = at(ptr, usize(n), false);
        if (!bytes) return 0;
        StringView id(reinterpret_cast<const char*>(bytes), usize(n));
        if (!meta_identifier(id)) fatal(e->loc, "invalid member identifier '{}'", id);
        return interner().intern(id);
    }

    i64 meta_options(Expr* e, i64 base) {
        if (!ok || base < 0 || u64(base) >= p->meta_member_options_.size()) return hard_fail(), 0;
        Parser::MetaMemberOptions opts = p->meta_member_options_[usize(base)];
        usize k = 0;
        for (int i = 0; ok && i < 5; ++i) {
            if (!(e->ival & (1 << i))) continue;
            Expr* item = e->cargs()[k++];
            if (i < 4 && item->kind == ExprKind::InitList) {
                if (i == 0) opts.name = 0;
                if (i == 1) opts.alignment = 0;
                if (i == 2) opts.width = -1;
                if (i == 3) opts.no_unique = false;
            } else if (i == 0) opts.name = meta_field_name(item);
            else if (i == 4) {
                Vec<i64> entries = meta_sequence(item);
                if (!ok) return 0;
                opts.annotations.clear();
                for (i64 value : entries) opts.annotations.push_back(p->meta_annotation_constant(value, item->loc));
            } else {
                i64 n = eval(item);
                if (!ok) return 0;
                if (i == 1) {
                    if (n < 1 || n > INT32_MAX || (n & (n - 1))) fatal(item->loc, "invalid member alignment");
                    opts.alignment = u32(n);
                } else if (i == 2) {
                    if (n < 0 || n > INT32_MAX) fatal(item->loc, "invalid member bit width");
                    opts.width = n;
                } else opts.no_unique = n != 0;
            }
        }
        return ok ? p->meta_intern_options(std::move(opts)) : 0;
    }
