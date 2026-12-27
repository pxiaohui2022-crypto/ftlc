// MIT License, see LICENSE
// Included in OmpAllocatePlan. User allocators on a target are private
// handles. Create them on entry to the worker, including a deferred worker,
// and destroy them after its private variables have gone out of scope.
    struct Use {
        Token handle{}, traits{}, space{};
        bool builtin=false;
    };
    Vec<Use> uses;
    static bool predefined(StringView n) {
        return n=="omp_default_mem_alloc" || n=="omp_large_cap_mem_alloc"
            || n=="omp_const_mem_alloc" || n=="omp_high_bw_mem_alloc"
            || n=="omp_low_lat_mem_alloc" || n=="omp_cgroup_mem_alloc"
            || n=="omp_pteam_mem_alloc" || n=="omp_thread_mem_alloc"
            || n=="ompx_gnu_pinned_mem_alloc" || n=="ompx_gnu_managed_mem_alloc";
    }
    void parse_uses() {
        take(Tok::LParen);
        auto name=[&]() {
            if (done() || at(i)!=Tok::Ident) fatal(loc,"expected an OpenMP uses_allocators identifier");
            return in[i++];
        };
        bool modified=(word("memspace") || word("traits")) && at(i+1)==Tok::LParen
            && (at(i+4)==Tok::Colon || at(i+4)==Tok::Comma);
        do {
            Use u;
            if (modified) {
                do {
                    bool traits=word("traits");
                    if (!traits && !word("memspace")) fatal(loc,"expected traits or memspace modifier");
                    Token& arg=traits ? u.traits : u.space;
                    if (arg.sym) fatal(loc,"repeated OpenMP uses_allocators modifier");
                    ++i;
                    take(Tok::LParen);
                    arg=name();
                    take(Tok::RParen);
                } while (accept(Tok::Comma));
                take(Tok::Colon);
            }
            u.handle=name();
            if (!modified && accept(Tok::LParen)) {
                u.traits=name();
                take(Tok::RParen);
            }
            if (u.space.sym) {
                StringView n=interner().name(u.space.sym);
                if (n!="omp_default_mem_space" && n!="omp_large_cap_mem_space" && n!="omp_const_mem_space"
                    && n!="omp_high_bw_mem_space" && n!="omp_low_lat_mem_space" && n!="ompx_gnu_managed_mem_space")
                    fatal(loc,"expected a predefined OpenMP memory space");
            }
            StringView n=interner().name(u.handle.sym);
            u.builtin=predefined(n);
            if (n=="omp_null_allocator") fatal(loc,"invalid null OpenMP allocator");
            if (u.builtin && (u.traits.sym || u.space.sym))
                fatal(loc,"modifiers on a predefined OpenMP allocator");
            if (any_of(uses,[&](const Use& old) { return old.handle.sym==u.handle.sym; }))
                fatal(loc,"repeated OpenMP uses_allocators handle");
            uses.push_back(u);
        } while (!modified && accept(Tok::Comma));
        take(Tok::RParen);
    }
    template<class Device,class Items> void prepare_target(Device& device,const Items& items,bool dynamic) {
        device.allocators=this;
        for (auto& s:specs) {
            if (!dynamic && s.allocator.empty())
                fatal(loc,"target allocate requires an allocator or requires dynamic_allocators");
            if (s.allocator.size()==1 && s.allocator[0].kind==Tok::Ident) {
                u32 sym=s.allocator[0].sym;
                s.local=any_of(uses,[&](const Use& u) { return !u.builtin && u.handle.sym==sym; });
                if (!dynamic && !s.local && !predefined(interner().name(sym)))
                    fatal(loc,"target allocator requires uses_allocators or requires dynamic_allocators");
            } else if (!dynamic) fatal(loc,"expected an OpenMP target allocator identifier");
        }
        for (const auto& u:uses) {
            u32 sym=u.handle.sym;
            if (any_of(items,[&](const auto& x){ return x.var.sym==sym; })
                || any_of(device.maps,[&](const auto& x){ return x.base_name() && x.base_name()->sym==sym; })
                || any_of(device.addresses,[&](const auto& x){ return x.var.sym==sym; }))
                fatal(u.handle.loc(),"conflicting OpenMP uses_allocators and data clauses");
            if (u.builtin) continue;
            bool c=!lex_options.cxx;
            emit(c ? "_Static_assert(__builtin_types_compatible_p(__typeof__(&"
                   : "static_assert(std::is_same_v<decltype(&");
            out.push_back(u.handle);
            emit(c ? "),omp_allocator_handle_t*)," : "),omp_allocator_handle_t*>,");
            emit("\"expected an OpenMP allocator handle variable\");");
            if (u.traits.sym) {
                String t=String(interner().name(u.traits.sym));
                if (c) emit("_Static_assert(!__builtin_types_compatible_p(__typeof__("+t+"),__typeof__(&"+t+"[0]))"
                            " && __builtin_types_compatible_p(__typeof__(&"+t+"[0]),const omp_alloctrait_t*),");
                else emit("static_assert(std::is_array_v<decltype("+t+")> && "
                          "std::is_same_v<decltype(&"+t+"[0]),const omp_alloctrait_t*>,");
                emit("\"expected a constant array of OpenMP allocation traits\");");
                omp_c_marker(out,loc,"__ftl.omp.traits");
                out.push_back(u.traits);
                emit(";");
                if (none_of(device.first,[&](const auto& x){ return x.sym==u.traits.sym; }))
                    device.first.push_back(u.traits);
            }
        }
    }
    void open_target() {
        for (const auto& u:uses) if (!u.builtin) {
            emit("omp_allocator_handle_t");
            out.push_back(u.handle);
            emit("=omp_init_allocator(");
            if (u.space.sym) out.push_back(u.space);
            else emit("omp_default_mem_space");
            if (u.traits.sym) {
                String t=String(interner().name(u.traits.sym));
                emit(",sizeof("+t+")/sizeof("+t+"[0]),"+t+");");
            } else emit(",0,(const omp_alloctrait_t*)0);");
        }
        for (const auto& s:specs) if (s.local) {
            emit("omp_allocator_handle_t "+s.handle+"=");
            copy(s.allocator);
            emit(";");
        }
    }
    void close_target() {
        for (usize j=uses.size();j;) {
            const auto& u=uses[--j];
            if (!u.builtin) {
                emit("omp_destroy_allocator(");
                out.push_back(u.handle);
                emit(");");
            }
        }
    }
