// MIT License, see LICENSE
// GCC libgomp's task-modified reductions share one 64-byte-aligned set
// of slots per worker. The implicit task and any explicit descendants
// remapped by GOMP_task_reduction_remap must refer to the same slots.
template<class Emit, class Item> struct OmpWorkReduction {
    Emit& emit;
    Vec<Token>& out;
    const Vec<Item>& items;
    usize count = 0;

    void descriptor() const {
        emit("unsigned long __ftl_work_data[] = {" + std::to_string(count) + ", "
             + std::to_string(((count+3)/4)*64) + ", 64, ~0UL, 0, 0, 0");
        usize slot = 0;
        for (const auto& v : items) if (v.task)
            emit(", (unsigned long)" + v.outside + ", " + std::to_string(16*slot++) + ", 0");
        emit("}; unsigned long* __ftl_work_group = __ftl_work_data;");
    }
    template<class Plan> void open_loop(Plan& plan, bool scratch = false) const {
        String extra = count ? "__ftl_work_group," : "0,";
        extra += scratch ? "&__ftl_last_mem" : "0";
        if (!plan.dispatch()) {
            // GCC also registers a dummy static workshare when the
            // worker computes its own bounds rather than asking libgomp.
            emit("GOMP_loop_start(0,1,1,2147483649L,0,0,0," + extra + ");");
            if (count) bind();
            plan.open(true);
            return;
        }
        unsigned sched = plan.schedule == "runtime" ? 0 : plan.schedule == "dynamic" ? 2
            : plan.schedule == "guided" ? 3 : 1;
        String size = !plan.chunk.empty() ? "__ftl_chunk" : sched < 2 ? "0" : "1";
        if (!plan.nonmonotonic) sched |= 1u << 31;
        emit("__ftl_omp_u64 __ftl_b, __ftl_e; int __ftl_has_chunk = ");
        emit(plan.ordered ? "GOMP_loop_ull_ordered_start" : "GOMP_loop_ull_start");
        emit("(1,0,__ftl_n,1," + std::to_string(sched) + "L," + size
             + ",&__ftl_b,&__ftl_e," + extra + ");");
        if (count) bind();
        emit("if (__ftl_has_chunk) do {");
        plan.open_range(true);
    }
    void bind() const {
        bool c = !lex_options.cxx;
        emit("unsigned char* __ftl_work_base = (unsigned char*)__ftl_work_group[2]"
             " + omp_get_thread_num()*__ftl_work_group[1];");
        usize slot = 0;
        for (const auto& v : items) if (v.task) {
            String off = std::to_string(16*slot++);
            String ptr = "(" + v.type + "*)(__ftl_work_base+" + off + ")";
            String flag = "__ftl_work_base[" + off + "+sizeof(" + v.type + ")]";
            if (c) {
                emit("_Static_assert((__builtin_classify_type((" + v.type + ")0)==1 || __builtin_classify_type(("
                     + v.type + ")0)==8) && sizeof(" + v.type + ")<=8, \"expected arithmetic OpenMP task reduction\");");
                omp_c_marker(out, v.var.loc(), "__ftl.omp.c.ref");
                emit("(");
            } else {
                emit("static_assert(std::is_arithmetic_v<" + v.type + "> && sizeof(" + v.type
                     + ")<=8, \"expected arithmetic OpenMP task reduction\");");
                emit(v.type + "&");
            }
            out.push_back(v.var);
            emit(c ? ", " + ptr + ");" : " = *" + ptr + ";");
            // A previously scheduled task may have already initialized
            // the slot. In particular, do not overwrite an in_reduction.
            emit("if (!" + flag + ") {" + flag + " = 1; *" + ptr);
            if (c && (v.op == "max" || v.op == "min")) emit(omp_c_limit(v.type, v.op == "max"));
            else if (v.op == "max" || v.op == "min")
                emit(" = std::numeric_limits<" + v.type + ">::" + (v.op == "max" ? "lowest" : "max") + "();");
            else if (v.op == "&") emit(" = ~(" + v.type + ")0;");
            else emit(v.op == "*" || v.op == "&&" ? " = 1;" : " = 0;");
            emit("}");
        }
    }
    void finish(bool parallel) const {
        // A parallel call returns the actual (possibly reduced) team size.
        // A worksharing construct combines on the primary thread after
        // its implicit barrier, then all workers drop their registrations.
        if (!parallel) emit("if (!omp_get_thread_num()) { unsigned __ftl_work_threads = omp_get_num_threads();");
        emit("for (unsigned __ftl_t=0; __ftl_t<__ftl_work_threads; ++__ftl_t) {"
             "unsigned char* __ftl_src=(unsigned char*)__ftl_work_group[2] + __ftl_t*__ftl_work_group[1];");
        usize slot = 0;
        for (const auto& v : items) if (v.task) {
            String off = std::to_string(16*slot++), dst = "*" + v.outside;
            emit("if (__ftl_src[" + off + "+sizeof(" + v.type + ")]) { const " + v.type
                 + " __ftl_value = *(" + v.type + "*)(__ftl_src+" + off + ");");
            if (v.op == "max" || v.op == "min")
                emit("if (__ftl_value " + String(v.op == "max" ? ">" : "<") + dst + ") " + dst + " = __ftl_value;");
            else emit(dst + " = " + dst + (v.op == "-" ? "+" : v.op) + " __ftl_value;");
            emit("}");
        }
        emit("}");
        if (parallel) emit("GOMP_taskgroup_reduction_unregister(__ftl_work_group);");
        else emit("} GOMP_workshare_task_reduction_unregister(0);");
    }
};
