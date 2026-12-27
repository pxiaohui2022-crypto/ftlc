// MIT License, see LICENSE
// GCC libgomp's task-modified reductions share one 64-byte-aligned set
// of slots per worker. The implicit task and any explicit descendants
// remapped by GOMP_task_reduction_remap must refer to the same slots.
template<class Emit, class Item> struct OmpWorkReduction {
    Emit& emit;
    OmpTaskReduction<Emit>& ops;
    const Vec<Item>& items;
    usize count = 0;

    static bool match(const Item& v) { return v.task; }
    void descriptor(bool parallel) const {
        ops.descriptor(items,count,"__ftl_work_data",match,parallel);
        emit("unsigned long* __ftl_work_group=__ftl_work_data;");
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
        emit("unsigned char* __ftl_work_base = (unsigned char*)__ftl_work_group[2]"
             " + omp_get_thread_num()*__ftl_work_group[1];");
        usize k=7;
        for (const auto& v : items) if (v.task) {
            ops.bind(v,"(__ftl_work_base+__ftl_work_group["+std::to_string(k+1)+"])",
                     "__ftl_work_group["+std::to_string(k)+"]");
            k+=3;
        }
    }
    void finish(bool parallel) const {
        // A parallel call returns the actual (possibly reduced) team size.
        // A worksharing construct combines on the primary thread after
        // its implicit barrier, then all workers drop their registrations.
        if (!parallel) emit("if (!omp_get_thread_num()) { unsigned __ftl_work_threads = omp_get_num_threads();");
        ops.combine(items,"__ftl_work_group","__ftl_work_threads",match);
        if (parallel) emit("GOMP_taskgroup_reduction_unregister(__ftl_work_group);");
        else emit("} GOMP_workshare_task_reduction_unregister(0);");
    }
};
