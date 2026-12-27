// MIT License, see LICENSE
// lastprivate(conditional:...) selects each list item's last actual
// assignment in sequential order, not the thread that finishes last.
template<class Emit, class Item> struct OmpConditionalLast {
    Emit& emit;
    Vec<Token>& out;
    const Vec<Item>& items;
    usize count = 0;
    bool shared = false, scratch = false;

    void prepare(bool parallel, bool workshare) {
        if (!count || !workshare) return;
        shared = true;
        scratch = !parallel;
        if (parallel) {
            emit("__ftl_omp_u64 __ftl_last_order[" + std::to_string(count) + "] = {0};"
                 "void* __ftl_last_mem = __ftl_last_order;");
        } else {
            // libgomp replaces the requested byte count with a pointer
            // to zeroed workshare storage, including in nowait regions.
            emit("void* __ftl_last_mem = (void*)(" + std::to_string(count) + "*sizeof(__ftl_omp_u64));");
        }
    }
    void declare(const Item& v) const {
        emit("int " + v.outside + "_wrote = 0; __ftl_omp_u64 " + v.outside + "_rank = 0;"
             + v.type + " " + v.outside + "_saved;");
    }
    void mark(const Item& v) const {
        omp_c_marker(out, v.var.loc(), "__ftl.omp.conditional");
        out.push_back(v.var);
        emit(v.outside + "_wrote;");
    }
    void reset() const {
        if (count) for (const auto& v : items) if (v.conditional) emit(v.outside + "_wrote = 0;");
    }
    void collect(StringView ordinal) const {
        if (!count) return;
        for (const auto& v : items) if (v.conditional) {
            String p = v.outside, rank = String(ordinal);
            // A floor iteration can contain multiple unrolled/tiled
            // points, executed serially by one worker in point order.
            emit("if (" + p + "_wrote && " + p + "_rank <= " + rank + ") {"
                 + p + "_rank = " + rank + "; " + p + "_saved = ");
            out.push_back(v.var);
            emit("; }");
        }
    }
    void publish() const {
        if (!count) return;
        if (shared) emit("GOMP_atomic_start();");
        for (const auto& v : items) if (v.conditional) {
            String p = v.outside;
            String best = "((__ftl_omp_u64*)__ftl_last_mem)[" + std::to_string(v.conditional-1) + "]";
            emit("if (" + p + "_rank > " + (shared ? best : String("0")) + ") {");
            if (shared) emit(best + " = " + p + "_rank;");
            emit("*" + p + " = " + p + "_saved; }");
        }
        if (shared) emit("GOMP_atomic_end();");
    }
};
