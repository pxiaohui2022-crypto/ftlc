// MIT License, see LICENSE
// Included in OmpTargetPlan. Iterator bounds can depend on the mapped
// object itself. Keep small maps in their original frame and grow the
// three arrays together when a runtime-sized section needs more rows.
    void grow_mapper_buffer() {
        emit(R"(
if (__ftl_map_count==__ftl_map_capacity) {
    unsigned long __ftl_stride=sizeof(void*)+sizeof(unsigned long)+sizeof(unsigned short);
    if (__ftl_map_capacity>~0UL/__ftl_stride/2) __builtin_trap();
    __ftl_map_capacity=__ftl_map_capacity<8?16:2*__ftl_map_capacity;
    unsigned long __ftl_bytes=__ftl_map_capacity*__ftl_stride;
)");
        emit(lex_options.cxx
            ? "void** p=(void**)__ftl_omp_red_alloc(8,__ftl_bytes);"
            : "void** p=(void**)__ftl_omp_c_red_alloc(8,__ftl_bytes);");
        emit("if (!p) __builtin_trap();"
             "unsigned long* z=(unsigned long*)(p+__ftl_map_capacity);"
             "unsigned short* t=(unsigned short*)(z+__ftl_map_capacity);");
        // Row zero of a target region is the worker packet. It has not
        // been supplied to GOMP_target_ext yet and must not be read.
        emit(String("for (unsigned long j=")+(mode==Region ? "1" : "0")+";j<__ftl_map_count;++j) {"
             "p[j]=__ftl_out_map[j]; z[j]=__ftl_out_size[j]; t[j]=__ftl_out_kind[j]; }");
        emit(lex_options.cxx
            ? "if (__ftl_map_owner) __ftl_omp_red_free(__ftl_map_owner);"
            : "if (__ftl_map_owner) __ftl_omp_c_red_free(__ftl_map_owner);");
        emit("__ftl_map_owner=p; __ftl_out_map=p; __ftl_out_size=z; __ftl_out_kind=t; }");
    }
    void free_mapper_buffer() {
        if (grow_mapper && !lex_options.cxx)
            emit("if (__ftl_map_owner) __ftl_omp_c_red_free(__ftl_map_owner);");
    }
    void iterator_members(const IteratorMap& group,u32 formal,const Mapping& outer) {
        bool c=!lex_options.cxx;
        emit("{");
        for (auto dim:group.dims) {
            substitute(dim.lo,formal);
            substitute(dim.hi,formal);
            substitute(dim.step,formal);
            iterator_range(dim);
        }
        for (auto item:group.items) {
            item.kind=decay(outer,item);
            if (mode==Update && !item.kind) continue;
            emit("{");
            String a="__ftl_object->"+String(interner().name(item.object[2].sym));
            if (c) emit("_Static_assert(!__builtin_types_compatible_p(__typeof__("+a+"),__typeof__(&"+a+"[0])),");
            else emit("static_assert(std::is_array_v<decltype("+a+")>,");
            emit("\"OpenMP mapper iterator requires an inline array of pointers\");");
            unsigned depth=0;
            for (const auto& d:group.dims) if (mentions(item,d.var.sym)) {
                open_iterator(d);
                ++depth;
            }
            substitute(item.object,formal);
            for (auto& dim:item.dims) {
                substitute(dim.low,formal);
                substitute(dim.length,formal);
            }
            // Freeze the slot, including any side effects in its indices.
            emit(c ? "__auto_type __ftl_slot=&(" : "auto* __ftl_slot=&(");
            copy(item.object);
            emit(");");
            emit(c ? "_Static_assert(__builtin_types_compatible_p(__typeof__(*__ftl_slot),__typeof__(&(*__ftl_slot)[0])),"
                   : "static_assert(std::is_pointer_v<std::remove_reference_t<decltype(*__ftl_slot)>>,");
            emit("\"expected a pointer element in an OpenMP mapper iterator\");");
            usize start=out.size();
            emit("(*__ftl_slot)");
            item.object.assign(out.begin()+start,out.end());
            out.resize(start);
            mapping(item,"0");
            scratch_row("0");
            if (mode!=Update)
                row("__ftl_slot","(unsigned long)__ftl_map[0]-(unsigned long)*__ftl_slot",mode==Exit ? "849" : "848");
            for (unsigned j=0;j<depth;++j) emit("}");
            emit("}");
        }
        emit("}");
    }
