// MIT License, see LICENSE
// Included inside ConstEval.

struct PromotionBuffer {
    Type* elem;
    i64 scalar;
    Vec<u8> bytes;
    UnionImage members;
};
PromotionBuffer* collecting = nullptr;

i64 append_input_element(Expr* item) {
    if (!collecting) return hard_fail(), 0;
    auto& dst = *collecting;
    Type* elem = dst.elem;
    if (dst.bytes.size() > eval_max_block_bytes - elem->size) return hard_fail(), 0;
    i64 value = eval(item);
    if (!ok) return 0;
    if (!elem->is_aggregate()) {
        store(dst.scalar, elem, value);
        value = dst.scalar;
    }
    if (auto it = union_members.find(u32(blk_of(value))); it != union_members.end()) {
        const auto& image = it->second;
        for (auto m = union_position(image, u32(value)); m != image.end() && m->offset - u32(value) < elem->size; ++m)
            if (subunion(elem, u32(value), *m)) {
                dst.members.push_back(*m);
                dst.members.back().offset += u32(dst.bytes.size()) - u32(value);
            }
    }
    if (const auto* data = at(value, elem->size, false)) dst.bytes.insert(dst.bytes.end(), data, data + elem->size);
    return 0;
}

i64 checked_template_copy(Expr* e, i64 candidate, i64 copy) {
    usize n = e->ty->size;
    const auto* a = at(candidate, n, false);
    const auto* b = at(copy, n, false);
    if (!a || !b) return hard_fail(), 0;
    auto mismatch = [&] { return throw_meta_exception(e, "reflect_constant", "copy changes a template argument"); };
    if (std::memcmp(a, b, n)) return mismatch();
    if (!union_members.empty()) {
        const auto x = union_members.find(u32(blk_of(candidate))), y = union_members.find(u32(blk_of(copy)));
        if ((x == union_members.end()) != (y == union_members.end())) return mismatch();
        if (x != union_members.end()) {
            if (x->second.size() != y->second.size()) return mismatch();
            for (const auto& left : x->second)
                if (none_of(y->second, [&](const auto& right) {
                    return left.owner == right.owner && left.offset == right.offset && left.name == right.name;
                })) return mismatch();
        }
    }
    return candidate;
}

i64 promote_input_range(Expr* e, bool text) {
    Type* elem = p->meta_entities_[usize(e->b->ival - 1)].owner;
    if (!elem || !elem->size || elem->size > eval_max_block_bytes) return hard_fail(), 0;
    PromotionBuffer buffer{elem, ptr_of(new_block(elem->size)), {}, {}};
    // Iterator operations can invoke another promotion recursively.
    Override sink(collecting, &buffer);
    eval(e->a);
    if (!ok) return 0;
    usize n = buffer.bytes.size();
    if (text && n > eval_max_block_bytes - elem->size) return hard_fail(), 0;
    Type* ty = p->promotion_type(elem, i64(n / elem->size + text));
    if (!ty) return hard_fail(), 0;
    u32 block = new_block(ty->size);
    if (!ok) return 0;
    if (n) std::memcpy(data(block), buffer.bytes.data(), n);
    if (!buffer.members.empty()) union_members[block] = std::move(buffer.members);
    return intern_array(e, block, ty);
}

i64 promote_array(Expr* e, StringView op, i64 src, i64 length) {
    Type* t = Types::unqual(e->a->ty);
    bool scalar = op == "#scalar", text = op == "#string";
    Type* elem = scalar ? t : e->b ? Types::unqual(t->base) : p->promotion_element(t);
    if (!elem || !elem->size) return hard_fail(), 0;
    bool sequence = !scalar && t == p->meta_range_;
    i64 count = 1;
    if (e->b) count = length;
    else if (sequence) {
        if (src <= 0 || u64(src) > p->meta_ranges_.size()) return hard_fail(), 0;
        count = i64(p->meta_ranges_[usize(src - 1)].size());
    } else if (!scalar && t->kind == TypeKind::Array) {
        count = t->count;
        if (text) {
            bool literal = p->meta_literal_objects_.contains(block_var(blk_of(src)));
            for (auto [idx, block] : strs)
                if (src == ptr_of(block)) {
                    literal = true;
                    break;
                }
            if (literal) --count;
        }
    } else if (!scalar && t->sd->std_array) {
        count = t->sd->bindings[1].second.value;
    } else if (!scalar) {
        const auto& fields = t->sd->fields;
        if (fields[1].ty->is_integer()) count = load(src + fields[1].offset, fields[1].ty);
        else if (t->sd->std_span && t->sd->bindings.size() == 2) count = t->sd->bindings[1].second.value;
        else return hard_fail(), 0;
        src = load(src + fields[0].offset, fields[0].ty);
    }
    if (!ok || count < 0 || u64(count) + text > eval_max_block_bytes / elem->size) return hard_fail(), 0;
    Type* ty = p->promotion_type(elem, count + text);
    if (!ty) return hard_fail(), 0;
    u32 b = new_block(ty->size);
    if (!ok) return 0;
    i64 dst = ptr_of(b);
    if (scalar) store(dst, elem, src);
    else if (sequence) {
        const auto& items = p->meta_ranges_[usize(src - 1)];
        for (i64 i = 0; i < count; ++i) store(dst + i * elem->size, elem, items[usize(i)]->ival);
    } else if (count) {
        usize n = usize(count) * elem->size;
        if (!at(src, n, false)) return 0;
        copy(dst, src, n, ty);
    }
    return intern_array(e, b, ty);
}

i64 intern_array(Expr* e, u32 b, Type* ty) {
    // new_block zero-fills the terminator, or the empty std::array object.
    Vec<u32> offsets;
    Var* v = p->nttp_global(ty, nullptr, 0);
    v->loc = e->loc;
    if (!ok || !p->pointer_offsets(ty, 0, offsets)
        || !p->image_relocs(*this, b, ty, v, offsets, v->data, v->relocs)) return hard_fail(), 0;
    for (const auto& r : v->relocs)
        if (r.string_index >= 0 || !r.target || !r.target->global || r.target->is_temp || r.target->tls
            || p->meta_literal_objects_.contains(r.target) || p->meta_extended_temporaries_.contains(r.target))
            return hard_fail(), 0;
    Parser::MetaEntity m{Parser::MetaKind::Variable, Types::void_type};
    m.variable = p->intern_nttp_object(v);
    p->meta_promoted_arrays_.insert(m.variable);
    return p->reflect_entity(m, e->loc)->ival;
}
