// MIT License, see LICENSE
// The initial device executes in its own team. Resolve the reduction in
// the enclosing taskgroup, then map that thread's slot into the target.
template<class Emit> struct OmpTargetReduction {
    Emit& emit;
    Vec<Token>& out;
    SrcLoc loc;
    OmpDependPlan<Emit> deps;
    struct Item { Token var; String type, outside, op; };
    Vec<Item> items;
    bool wrapper=false;
    bool has(u32 sym) const {
        return any_of(items,[&](const auto& v) { return v.var.sym==sym; });
    }
    void add(Token var,const String& op) {
        if (has(var.sym)) fatal(var.loc(),"repeated OpenMP target in_reduction item");
        String id=std::to_string(items.size());
        items.push_back({var,"__ftl_target_type"+id,"__ftl_target_out"+id,op});
    }
    template<class Plan> void prepare(Plan& d) {
        if (items.empty()) return;
        if (d.ancestor || d.teams || !d.allocators->specs.empty())
            fatal(loc,"unsupported OpenMP target in_reduction combination");
        bool c=!lex_options.cxx;
        for (const auto& m:d.maps) if (auto* v=m.base_name(); v && has(v->sym))
            fatal(v->loc(),"repeated OpenMP target mapping for in_reduction item");
        for (const auto& item:d.addresses) if (has(item.var.sym))
            fatal(loc,"invalid device address clause with OpenMP in_reduction");
        for (const auto& v:items) {
            emit(c ? "typedef __typeof__(" : "using "+v.type+"=std::remove_reference_t<decltype(");
            out.push_back(v.var);
            emit(c ? ") "+v.type+";" : ")>;");
            emit(v.type+"* "+v.outside+(c ? "=&" : "=__ftl_omp_address("));
            out.push_back(v.var);
            emit(c ? ";" : ");");
            omp_task_check(emit,v);
        }
        wrapper=d.nowait || !d.deps.empty();
        if (wrapper) {
            // Remapping before enqueue would let multiple deferred tasks
            // race on the encountering thread's slot. A real task owns
            // the dependency edges and issues one included target call.
            if (!d.device.empty() || !d.test.empty() || !d.limit.empty() || !d.addresses.empty() || d.defaults)
                fatal(loc,"unsupported clause on deferred OpenMP target in_reduction");
            deps.clauses.swap(d.deps.clauses);
            std::swap(deps.dynamic,d.deps.dynamic);
            deps.prepare();
            for (const Token& v:d.first) if (!c) {
                emit("static_assert(std::is_trivially_copyable_v<std::remove_reference_t<decltype(");
                out.push_back(v);
                emit(")>>,\"non-trivial deferred OpenMP target firstprivate in reduction\");");
            }
            if (c) omp_c_marker(out,loc,"__ftl.omp.c.task");
            else emit("__ftl_omp_run_task");
            emit(d.nowait ? "(1," : "(0,");
            emit(deps.empty() ? "0,(void**)0," : "8,__ftl_deps,");
            emit("0,(void*)0,[&,__ftl_omp_target_marker");
            for (const auto& v:items) emit(","+v.outside);
            UnorderedSet<u32> seen;
            for (const auto& m:d.maps) {
                auto* name=m.base_name(true);
                if (!name || !m.mapper.empty()) fatal(loc,"deferred target in_reduction requires direct object maps");
                if (seen.insert(name->sym).second) {
                    emit(",&");
                    out.push_back(*name);
                }
            }
            for (const Token& v:d.first) if (seen.insert(v.sym).second) {
                emit(",");
                out.push_back(v);
            }
            emit(c ? "] {" : "]() mutable {");
            d.nowait=false;
        }
        omp_task_remap(emit,out,loc,items,items.size(),false);
        for (const auto& v:items) d.maps.push_back({{v.var},{},3});
    }
    void finish() {
        if (!wrapper) return;
        emit("});");
        deps.finish();
    }
};
