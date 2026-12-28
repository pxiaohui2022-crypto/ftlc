// MIT License, see LICENSE
// Included in ConstEval. An exception lives in the evaluator's own object
// store. Never confuse an evaluation failure (UB, a limit, etc.) with throw.
struct Exception {
    Type* type = nullptr;
    i64 address = 0;
    Parser::ConstantThrow lifetime{};
    SrcLoc site{};
};
Exception pending_exception{};
Exception* handled_exception = nullptr;
String exception_reason{};
UnorderedMap<u64, u32> exception_messages{};

// For both user-constructed and library-thrown exceptions, copy the message
// before a throwing call frame goes away. Place both views in one allocation
// so a throw or rethrow always preserves a single lifetime for the message.
i64 exception_object(SrcLoc loc, StringView text, i64 origin, i64 site) {
    Type* t = p->meta_exception_type(loc);
    u32 obj = new_lasting_block(t->size);
    String ordinary;
    bool utf8 = lex_options.execution == ExecutionCharset::Utf8;
    bool representable = utf8 || encode_execution(text, ordinary);
    usize offset = utf8 ? 0 : text.size() + 1;
    u32 buf = new_lasting_block(text.size() + 1 + (!utf8 && representable ? ordinary.size() + 1 : 0));
    if (!ok) return 0;
    if (!text.empty()) std::memcpy(data(buf), text.data(), text.size());
    if (representable && !ordinary.empty()) std::memcpy(data(buf) + offset, ordinary.data(), ordinary.size());
    exception_messages[obj] = buf;
    mem[buf].written = mem[buf].is_const = true;
    i64 address = ptr_of(obj);
    // A library exception bypasses the source-level copy constructor. Set
    // the same identity used by virtual calls through std::exception&.
    store(address + t->sd->cid_offset, Types::int_type, t->sd->class_id);
    for (const Field& field : t->sd->fields) {
        StringView name = interner().name(field.name);
        i64 slot = address + field.offset;
        if (name == "__text") store(slot, field.ty, representable ? ptr_of(buf, offset) : 0);
        else if (name == "__utf8") store(slot, field.ty, ptr_of(buf));
        else if (name == "__length") store(slot, field.ty, i64(text.size()));
        else if (name == "__origin") store(slot, field.ty, origin);
        else if (name == "__site") {
            if (site) copy(slot, site, field.ty->size);
            else {
                String file;
                u32 line = p->presumed_line_file(loc, &file);
                String fn = cur_fn ? p->pretty_name(cur_fn) : String();
                const auto& fields = field.ty->sd->fields;
                if (fields.size() != 4) return hard_fail(), 0;
                store(slot + fields[0].offset, fields[0].ty, str_addr(p->execution_literal(file, loc)->ival));
                store(slot + fields[1].offset, fields[1].ty, str_addr(p->execution_literal(fn, loc)->ival));
                store(slot + fields[2].offset, fields[2].ty, line);
                store(slot + fields[3].offset, fields[3].ty, loc.col);
            }
        }
    }
    return address;
}

i64 make_exception(Expr* e) {
    i64 data = eval(e->a);
    i64 length = -1;
    Type* element = e->a->ty->base;
    if (!ok) return 0;
    if (e->a->ty->is_class()) {
        const auto& fields = e->a->ty->sd->fields;
        if (fields.size() != 2) return hard_fail(), 0;
        element = fields[0].ty->base;
        length = load(data + fields[1].offset, fields[1].ty);
        data = load(data + fields[0].offset, fields[0].ty);
        if (length < 0 || u64(length) > eval_max_block_bytes) return hard_fail(), 0;
    }
    String text;
    for (i64 i = 0; ok && (length < 0 || i < length); ++i) {
        char c = char(load(data+i, Types::char_type));
        if (length < 0 && !c) break;
        text.push_back(c);
    }
    if (lex_options.execution != ExecutionCharset::Utf8 && element && Types::unqual(element) == Types::char_type)
        text = execution_to_utf8(text);
    const auto& args = e->b->cargs();
    i64 from = eval(args[0]), site = args.size() == 2 ? eval(args[1]) : 0;
    return ok ? exception_object(e->loc, text, from, site) : 0;
}

i64 throw_meta_exception(Expr* e, StringView name, const String& message) {
    Expr* from = p->meta_query_identity(name, e->loc);
    i64 obj = exception_object(e->loc, message, from ? from->ival : 0, 0);
    if (!ok) return 0;
    pending_exception = {p->meta_exception_, obj, {}, e->loc};
    if (trace) exception_reason = "uncaught std::meta::exception in " + String(name) + ": " + message;
    hard = true;
    ok = false;
    if (auto it = p->meta_unwind_.find(e); it != p->meta_unwind_.end()) unwind_exception(it->second);
    return 0;
}

void unwind_exception(Expr* cleanup) {
    if (!cleanup) return;
    auto original = exchange(pending_exception, Exception{});
    ok = true;
    eval(cleanup);
    if (!ok) {
        pending_exception = {};
        hard_fail();
        return;
    }
    pending_exception = original;
    ok = false;
}

i64 throw_value(Expr* point) {
    auto it = p->constant_throws_.find(point);
    if (it == p->constant_throws_.end()) return hard_fail(), 0;
    auto plan = it->second;
    if (!plan.storage) {
        if (!handled_exception) {
            if (trace) stop(point->loc, "rethrow without an active exception");
            return hard_fail(), 0;
        }
        pending_exception = *handled_exception;
    } else {
        Type* t = plan.storage->ty->base;
        i64 obj = ptr_of(new_lasting_block(t->size));
        u32 b = decl_block(plan.storage);
        if (!ok) return 0;
        store(ptr_of(b), plan.storage->ty, obj);
        eval(plan.init);
        if (!ok) return 0;
        if (t == p->meta_exception_) {
            for (const Field& field : t->sd->fields) {
                if (interner().name(field.name) != "__utf8") continue;
                i64 text = load(obj + field.offset, field.ty);
                if (!ok || blk_of(text) >= mem.size()) return hard_fail(), 0;
                // A throw creates a distinct copy, also when the source
                // object predates the try block or is another exception.
                u32 source = u32(blk_of(text));
                u32 dest = new_lasting_block(mem[source].size);
                if (!ok) return 0;
                copy(ptr_of(dest), text, mem[source].size);
                for (const Field& view : t->sd->fields) {
                    StringView name = interner().name(view.name);
                    if (name != "__text" && name != "__utf8") continue;
                    i64 old = load(obj + view.offset, view.ty);
                    if (old) store(obj + view.offset, view.ty, ptr_of(dest, old - text));
                }
                exception_messages[u32(blk_of(obj))] = dest;
                break;
            }
        }
        pending_exception = {t, obj, plan, point->loc};
        if (trace) exception_reason = "uncaught exception of type '" + Types::display(t) + "'";
    }
    hard = true;
    ok = false;
    unwind_exception(plan.cleanup);
    return 0;
}

bool matches_exception(Type* type, u32* adjustment) {
    Type* thrown = pending_exception.type;
    if (!type || p->same_type(type, thrown)) return true;
    if (type->is_ptr() && thrown->is_ptr() && !type->mem_of && !thrown->mem_of) {
        if (thrown->nullp) return true;
        if (thrown->pcv & ~type->pcv) return false;
        if (p->same_type(type->base, thrown->base)) return true;
        if (!p->class_ptr_catch(thrown, type)) return false;
        return type->base == Types::void_type || p->nv_base_offset(type->base, thrown->base, adjustment);
    }
    if (type->is_class() && thrown->is_class() && p->catchable_base(type, thrown))
        return p->nv_base_offset(type, thrown, adjustment);
    return false;
}

void finish_exception(const Exception& old) {
    if (pending_exception.type && pending_exception.address == old.address) return; // rethrow
    if (old.lifetime.destroy && (ok || pending_exception.type)) {
        // The throwing call frame may no longer exist. Rebind the destination
        // of the original construction for its final destructor invocation.
        usize mark = env.size();
        env_push(old.lifetime.storage, reg, old.address);
        i64 saved = ret;
        if (pending_exception.type) unwind_exception(old.lifetime.destroy);
        else eval(old.lifetime.destroy);
        ret = saved;
        env.resize(mark);
    }
    auto& block = mem[blk_of(old.address)];
    block.dead = block.opaque = true;
    block.ended = 1;
    auto it = exception_messages.find(blk_of(old.address));
    if (it != exception_messages.end()) {
        auto& text = mem[it->second];
        text.dead = text.opaque = true;
        text.ended = 1;
        exception_messages.erase(it);
    }
}

Flow try_constant(Stmt* s) {
    bool was_hard = hard;
    Flow result = Next;
    if (s->expr) result = exec(s->body);
    else {
        // Skip the runtime-only saves of the cap level and three TLS slots.
        for (usize i = 4; ok && i < s->body->clist().size(); ++i) {
            result = exec(s->body->clist()[i]);
            if (result != Next) break;
        }
    }
    if (!pending_exception.type) return result;
    for (Stmt* h : s->clist()) {
        auto it = p->constant_catches_.find(h);
        if (it == p->constant_catches_.end()) continue;
        auto handler = it->second;
        u32 offset = 0;
        if (!matches_exception(handler.type, &offset)) continue;
        Exception caught = exchange(pending_exception, Exception{});
        Override active(handled_exception, &caught);
        hard = was_hard;
        ok = true;
        if (Var* v = h->init ? h->init->var : nullptr) {
            u32 b = decl_block(v);
            if (!ok) return Next;
            if (handler.type->is_ptr() && !p->same_type(handler.type, caught.type)) {
                i64 value = caught.type->nullp ? 0 : load(caught.address, caught.type);
                i64 target = ptr_of(b);
                if (v->ty->kind == TypeKind::Ref) {
                    target = ptr_of(new_block(handler.type->size));
                    store(ptr_of(b), v->ty, target);
                }
                store(target, handler.type, value ? value + offset : 0);
            }
            else if (v->ty->kind == TypeKind::Ref) store(ptr_of(b), v->ty, caught.address + offset);
            else if (handler.copy) {
                reg_set(handler.source, caught.address + offset);
                eval(handler.copy);
                if (!ok) {
                    // [except.terminate] A failed copy into the handler
                    // parameter cannot be caught by an outer handler.
                    pending_exception = {};
                    return hard_fail(), Next;
                }
            }
            else if (v->ty->is_owning()) return hard_fail(), Next;
            else copy(ptr_of(b), caught.address + offset, v->ty->size);
        }
        result = exec(handler.body);
        // Return, break and throw already carry the parser's scope cleanup.
        if (ok && handler.destroy && result == Next) eval(handler.destroy);
        if (Var* v = h->init ? h->init->var : nullptr)
            if (Slot* local = env_slot(v); local && local->b < mem.size()) {
                auto& b = mem[local->b];
                b.dead = b.opaque = true;
                b.ended = 1;
            }
        if (ok && handler.rethrow && result == Next) pending_exception = caught, ok = false;
        finish_exception(caught);
        return result;
    }
    unwind_exception(s->step);
    return Next;
}
