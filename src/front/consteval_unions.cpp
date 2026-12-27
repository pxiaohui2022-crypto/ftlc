// MIT License, see LICENSE
// Included inside ConstEval.

// Block numbers are reused when a frame returns. The table is sparse so
// evaluations without unions need no per-block allocation.
using UnionImage = Parser::UnionImage;
using UnionMember = Parser::UnionMember;
UnorderedMap<u32, UnionImage> union_members;
Expr* writing_array = nullptr;

// [expr.unary.op] Taking a member's address is not an access to its
// stored value. Give static subobject pointers a distinct interpreter
// block per path. The offset remains relative to the complete object.
// Only a real read (or write) checks the active-member chain.
UnorderedMap<u64, u32> projected_pointer_ids;
UnorderedMap<u32, Pair<u32, u32>> projected_pointers;

i64 projected_pointer(i64 address, u32 path) {
    if (!ok || !path) return address;
    u32 b = u32(blk_of(address));
    if (b >= mem.size() || path > p->member_paths_.size()) return hard_fail(), 0;
    u64 key = (u64(b) << 32) | path;
    auto [it, fresh] = projected_pointer_ids.try_emplace(key, 0);
    if (fresh) {
        it->second = new_lasting_block(1);
        if (!ok) return 0;
        mem[it->second].opaque = true;
        projected_pointers[it->second] = {b, path};
    }
    return ptr_of(it->second, u32(address));
}

i64 projection_storage(i64 pointer, u32* path = nullptr) const {
    if (projected_pointers.empty()) return pointer;
    auto it = projected_pointers.find(u32(blk_of(pointer)));
    if (it == projected_pointers.end()) return pointer;
    if (path) *path = it->second.second;
    return ptr_of(it->second.first, u32(pointer));
}

i64 projection_deref(i64 pointer, u32 size) {
    u32 path = 0;
    i64 address = projection_storage(pointer, &path);
    while (path && ok) {
        auto& step = p->member_paths_[path - 1];
        if (!fits(u32(address) - step.start, size, step.size)) {
            if (trace) stop(here(), "access outside the designated member");
            return hard_fail(), 0;
        }
        if (step.is_mutable) {
            if (trace) stop(here(), "read of a mutable subobject with static storage duration");
            return hard_fail(), 0;
        }
        if (!union_access(step.owner, ptr_of(u32(blk_of(address)), step.offset), step.name, false)) return 0;
        path = step.parent;
    }
    return address;
}

// An address alone cannot distinguish &u.x from &u.y. Keep the path for
// local pointer and reference bindings, including copies of those bindings.
// A write through such a binding is *not* a union member assignment.
struct UnionAlias { Expr* member; i64 address; };
UnorderedMap<u32, UnionAlias> union_aliases;

void bind_union_alias(Var* v, Expr* src, i64 value, usize caller = 0, usize frame = 0) {
    if (p->tracked_members_.empty() || !src || (!v->ty->is_ptr() && v->ty->kind != TypeKind::Ref)) return;
    Slot* slot = env_slot(v);
    if (!slot) return;
    u32 key = u32(slot - env.data());
    if (!projected_pointers.empty() && projected_pointers.contains(u32(blk_of(value)))) {
        union_aliases.erase(key);
        return;
    }
    while (src->kind == ExprKind::Cast) src = src->a;
    if (src->kind == ExprKind::AddrOf) {
        for (Expr* member = src->a; member->kind == ExprKind::Member; member = member->a)
            if (member->in_union && p->tracked_members_.contains(member)) {
                union_aliases[key] = {member, value};
                return;
            } else value -= member->ival;
    } else if (src->kind == ExprKind::Var) {
        // Parameter arguments belong to the caller, even in recursion.
        for (usize k = frame ? frame : env.size(); k-- > (frame ? caller : env_base);) {
            if (env[k].v != src->var) continue;
            if (auto it = union_aliases.find(u32(k)); it != union_aliases.end()) {
                UnionAlias alias = it->second;
                union_aliases[key] = alias;
                return;
            }
            break;
        }
    }
    union_aliases.erase(key);
}

void check_union_alias(Expr* src) {
    while (src->kind == ExprKind::Cast || src->kind == ExprKind::Add || src->kind == ExprKind::Sub)
        src = src->a;
    if (src->kind != ExprKind::Var) return;
    Slot* slot = env_slot(src->var);
    if (!slot) return;
    auto it = union_aliases.find(u32(slot - env.data()));
    if (it == union_aliases.end()) return;
    auto [member, at] = it->second;
    for (; ok && member->kind == ExprKind::Member; member = member->a) {
        at -= member->ival;
        union_member_address(member, at, false);
    }
}

// A constexpr loop can touch every element of a large union array.
// Keep each live block ordered by offset, including after subobject copies.
static auto union_position(auto& image, u32 offset) {
    if (image.empty() || image.back().offset < offset) return image.end();
    return std::ranges::lower_bound(image, offset, {}, &UnionMember::offset);
}

void restore_union_members(Var* v, u32 b) {
    if (p->union_images_.empty()) return;
    auto it = p->union_images_.find(v);
    if (it == p->union_images_.end()) return;
    auto& image = union_members[b] = it->second;
    if (!std::ranges::is_sorted(image, {}, &UnionMember::offset))
        std::ranges::sort(image, {}, &UnionMember::offset);
}

void save_union_members(Var* v, u32 b) {
    if (!v || !lex_options.reflection) return;
    auto it = union_members.find(b);
    if (it != union_members.end() && !it->second.empty()) p->union_images_[v] = it->second;
    else if (!p->union_images_.empty()) p->union_images_.erase(v);
}

static bool subunion(Type* t, u32 offset, const UnionMember& member) {
    if (member.offset < offset || member.offset - offset >= t->size) return false;
    while (t->kind == TypeKind::Array) {
        t = t->base;
        if (!t->size) return false;
        offset += (member.offset - offset) / t->size * t->size;
    }
    if (!t->is_class() || !t->sd) return false;
    if (t->sd == member.owner && offset == member.offset) return true;
    for (const auto& b : t->sd->bases)
        if (subunion(b.ty, offset + b.offset, member)) return true;
    for (const auto& f : t->sd->fields)
        if (subunion(f.ty, offset + f.offset, member)) return true;
    return false;
}

void copy_union_members(i64 dst, i64 src, usize n, Type* t) {
    if (union_members.empty() || dst == src) return;
    auto src_it = union_members.find(u32(blk_of(src)));
    auto dst_it = union_members.find(u32(blk_of(dst)));
    if (src_it == union_members.end() && dst_it == union_members.end()) return;
    // Stash before erasing so overlapping assignments and assigning one
    // array element to another cannot destroy the source's discriminants.
    UnionImage items;
    if (src_it != union_members.end()) {
        const auto& image = src_it->second;
        for (auto it = union_position(image, u32(src)); it != image.end() && it->offset - u32(src) < n; ++it) {
            if (t && !subunion(t, u32(src), *it)) continue;
            items.push_back(*it);
            items.back().offset += u32(dst) - u32(src);
        }
    }
    if (items.empty() && dst_it == union_members.end()) return;
    auto& to = union_members[u32(blk_of(dst))];
    auto first = union_position(to, u32(dst)), last = union_position(to, u32(dst) + u32(n));
    // An enclosing union can start at precisely the same byte as its
    // contained member. Retain its tag when only the member is assigned.
    usize copied = items.size();
    if (t)
        for (auto it = first; it != last; ++it)
            if (!subunion(t, u32(dst), *it)) items.push_back(*it);
    if (items.size() != copied) std::ranges::sort(items, {}, &UnionMember::offset);
    if (usize(last - first) == items.size()) std::copy(items.begin(), items.end(), first);
    else to.insert(to.erase(first, last), items.begin(), items.end());
}

// [class.union.general] starts the new subobject's lifetime without
// initializing any of its other fields. Reuse the interpreter's normal
// partial-initialization checks, leaving padding and inactive unions alone.
void reset_union_storage(u32 b, u32 offset, u32 size, Type* assigned) {
    Blk& block = mem[b];
    if (!block.partial && (!assigned || !assigned->is_aggregate())) return;
    if (inited.size() < heap.size()) inited.resize(heap.size());
    u8* bits = inited.data() + block.off;
    if (!block.partial) {
        std::memset(bits, 1, block.size);
        block.filled = block.size;
    } else {
        for (usize i = offset; i < offset + size; ++i) block.filled += !bits[i], bits[i] = 1;
    }
    auto clear = [&](auto& self, Type* t, u32 off) -> void {
        if (t->kind == TypeKind::Array) {
            for (i64 i = 0; i < t->count; ++i) self(self, t->base, off + u32(i) * t->base->size);
        } else if (t->is_class() && t->sd) {
            if (t->sd->is_union) return;
            for (const auto& base : t->sd->bases) self(self, base.ty, off + base.offset);
            for (const Field& f : t->sd->fields) self(self, f.ty, off + f.offset);
        } else if (fits(off, t->size, block.size)) {
            for (usize i = off; i < off + t->size; ++i) block.filled -= bits[i], bits[i] = 0;
        }
    };
    if (assigned && assigned->is_aggregate()) clear(clear, assigned, offset);
    block.partial = block.check_init = block.filled != block.size;
    block.written = !block.partial;
}

bool union_access(Type* t, i64 at, u32 name, bool write, Type* assigned = nullptr) {
    if (!ok || !name) return ok;
    u32 b = u32(blk_of(at)), offset = u32(at);
    if (b >= mem.size() || offset > mem[b].size || t->size > mem[b].size - offset) return hard_fail();
    auto& image = union_members[b];
    auto pos = union_position(image, offset);
    for (auto it = pos; it != image.end() && it->offset == offset; ++it) {
        auto& active = *it;
        if (active.owner != t->sd) continue;
        if (active.name == name) return true;
        if (!write) break;
        if (assigned && assigned->elem()->is_class()) {
            Type* elem = assigned->elem();
            if (!p->trivially_default_constructible(elem, false, false) || p->default_ctor_deleted(elem)) {
                if (trace) stop(here(), "assignment cannot start the lifetime of this union member");
                return hard_fail();
            }
        }
        // Activating another member ends the lifetime of any unions nested
        // in the old one, including those sharing the same address.
        reset_union_storage(b, offset, t->size, assigned);
        u32 old = exchange(active.name, name);
        for (const Field& f : t->sd->fields)
            if (f.name == old && Parser::carries_union(f.ty)) {
                auto last = union_position(image, offset + t->size);
                auto remove = [&](const UnionMember& m) { return subunion(f.ty, offset + f.offset, m); };
                image.erase(std::remove_if(pos, last, remove), last);
                break;
            }
        return true;
    }
    if (write) {
        image.insert(pos, UnionMember{t->sd, offset, name, t->size});
        return true;
    }
    if (trace) stop(here(), "read of an inactive union member");
    return hard_fail();
}

i64 union_member_address(Expr* e, i64 base, bool write, bool address_only = false) {
    if (ok && !p->tracked_members_.empty())
        if (auto a = p->tracked_members_.find(e); a != p->tracked_members_.end()) {
            if (address_only || a->second.is_mutable) {
                u32 path = 0;
                i64 actual = projection_storage(base, &path);
                if (u64 b = blk_of(actual); b < mem.size() && mem[b].named) {
                    if (address_only) return projected_pointer(actual + e->ival, p->member_path(e, u32(actual), a->second, path));
                    if (trace) stop(here(), "read of a mutable subobject with static storage duration");
                    return hard_fail(), 0;
                }
            }
            if (Parser::tracks_union(e->a->ty))
                union_access(e->a->ty, base, a->second.name, write, e->ty);
        }
    return base + e->ival;
}
