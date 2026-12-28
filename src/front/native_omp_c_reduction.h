// MIT License, see LICENSE
// Included inside OmpReductions. C keeps the shared clause parser and
// iteration planner but uses typed declarations and ordinary C expressions.
    void c_runtime() {
        if (lex_options.native_omp) emit(R"(
extern void* omp_aligned_alloc(unsigned long,unsigned long,unsigned long) __attribute__((__nothrow__));
extern void omp_free(void*,unsigned long) __attribute__((__nothrow__));
static inline void* __ftl_omp_c_red_alloc(unsigned long a,unsigned long n) { return omp_aligned_alloc(a,n,1); }
static inline void __ftl_omp_c_red_free(void* p) { omp_free(p,1); }
)");
        else emit(R"(
extern void* aligned_alloc(unsigned long,unsigned long) __attribute__((__nothrow__));
extern void free(void*) __attribute__((__nothrow__));
static inline void* __ftl_omp_c_red_alloc(unsigned long a,unsigned long n) { return aligned_alloc(a,n); }
static inline void __ftl_omp_c_red_free(void* p) { free(p); }
)");
        emit(R"(
static inline void __ftl_omp_c_dim(unsigned long* first,unsigned long* count,
                                  unsigned long lo,unsigned long n,unsigned long extent) {
    if (!n || (extent && (lo>=extent || n>extent-lo))) __builtin_trap();
    if (*count>1 && (lo || n!=extent)) __builtin_trap();
    if ((extent && *first>(~0UL-lo)/extent) || *count>~0UL/n) __builtin_trap();
    *first=*first*extent+lo;
    *count*=n;
}
)");
    }
    void c_leaf(const String& type,const String& name) {
        emit("typedef __typeof__");
        out.back().suffix |= SufOmpReduction;
        emit("("+type+") "+name+";");
    }
    void c_expression(const Decl& d,bool init) {
        emit(d.type+"* __ftl_dst=("+d.type+"*)__ftl_out; "+d.type+"* __ftl_src=("+d.type+"*)__ftl_in;");
        if (init) {
            emit(d.type);
            if (d.c_init.empty()) emit("omp_priv={0}");
            else if (d.c_init.front().kind!=Tok::Ident || interner().name(d.c_init.front().sym)!="omp_priv")
                emit("omp_priv;");
        }
        for (const auto& t:init?d.c_init:d.c_join) {
            if (t.kind==Tok::Ident) {
                StringView n=interner().name(t.sym);
                if (n=="omp_in" || n=="omp_orig") { emit("(*__ftl_src)"); continue; }
                if (n=="omp_out") { emit("(*__ftl_dst)"); continue; }
            }
            out.push_back(t);
        }
        emit(";");
        if (init) emit("*__ftl_dst=omp_priv;");
    }
    void c_declare(const Vec<Token>& type,Decl d,SrcLoc loc) {
        if (type.front().kind==Tok::KwConst || type.front().kind==Tok::KwVolatile)
            fatal(loc,"qualified C OpenMP reduction type");
        emit("typedef "); copy(type); emit(d.type+";");
        c_leaf(d.type,d.type+"_leaf");
        emit("_Static_assert(__builtin_types_compatible_p("+d.type+","+d.type+"_leaf),\"invalid OpenMP reduction type\");");
        for (const auto& old:decls) if (old.op==d.op && old.stop==d.stop)
            emit("_Static_assert(!__builtin_types_compatible_p("+d.type+","+old.type+"),\"duplicate OpenMP reduction\");");
        if (builtin(d.op)>=0) {
            String kind="__builtin_classify_type(*(("+d.type+"*)0))";
            emit("_Static_assert("+kind+"!=1 && "+kind+"!=8 && "+kind+"!=9,\"predefined OpenMP reduction\");");
        }
        if (d.exported) for (bool init:{false,true}) {
            emit("static inline void "+d.type+(init?"_init":"_join")+"(void* __ftl_out,void* __ftl_in){");
            c_expression(d,init);
            emit("}");
        }
        decls.push_back(std::move(d));
    }
    template<class Item> void c_section(const Item& v) {
        const auto& r=v.red;
        String array(interner().name(v.var.sym));
        emit(v.type+"* "+v.outside+"="+array+";");
        emit("unsigned long "+r.lo()+"=0, "+r.count()+"=1;");
        String shift;
        bool multiple=false;
        for (usize k=0;k<r.dims.size();++k) {
            const auto& d=r.dims[k];
            String part=r.policy()+"_"+std::to_string(k),lo=part+"_lo",n=part+"_n",extent=part+"_extent";
            String ptr="__builtin_types_compatible_p(__typeof__("+array+"),__typeof__(&"+array+"[0]))";
            if (k || (!d.single && d.length.empty()))
                emit("_Static_assert(!"+ptr+",\"unknown OpenMP array extent\");");
            String size="(("+ptr+"?0:sizeof("+array+"))/sizeof("+array+"[0]))";
            emit("const unsigned long "+extent+"="+size+";");
            auto literal=[](const Vec<Token>& ts) { return ts.size()==1 && ts[0].kind==Tok::IntLit; };
            if ((d.lower.empty() || literal(d.lower)) && (d.single || d.length.empty() || literal(d.length))) {
                String l=d.lower.empty()?"0":std::to_string(d.lower[0].ival);
                String n=d.single?"1":d.length.empty()?size+"-"+l:std::to_string(d.length[0].ival);
                String dynamic="!__builtin_constant_p("+size+") || ";
                emit("_Static_assert("+dynamic+"!"+size+" || ("+l+"<"+size+" && "+n+"<="+size+"-"+l+
                     "),\"OpenMP reduction section out of bounds\");");
                if (multiple)
                    emit("_Static_assert("+dynamic+"(!"+l+" && "+n+"=="+size+
                         "),\"noncontiguous OpenMP reduction section\");");
            }
            multiple |= literal(d.length) && d.length[0].ival>1;
            emit("__auto_type "+lo+"=(");
            if (d.lower.empty()) emit("0"); else copy(d.lower);
            emit(");__auto_type "+n+"=(");
            if (d.single) emit("1");
            else if (d.length.empty()) emit(extent+"-"+lo);
            else copy(d.length);
            emit(");");
            emit(omp_c_integral(lo)+omp_c_integral(n));
            if (r.task && !k && !d.lower.empty() && !literal(d.lower))
                shift=task_shift(r,lo,ptr,"sizeof("+v.type+")/sizeof("+r.policy()+")");
            else emit("if ("+lo+"<0) __builtin_trap();");
            emit("if ("+n+"<=0) __builtin_trap();");
            emit("__ftl_omp_c_dim(&"+r.lo()+",&"+r.count()+","+lo+","+n+","+extent+");");
            array+="[0]";
        }
        String width="(sizeof("+array+")/sizeof("+r.policy()+"))";
        emit("__ftl_omp_c_dim(&"+r.lo()+",&"+r.count()+",0,"+width+","+width+");");
        if (!shift.empty()) emit(r.lo()+"+="+shift+";");
    }
    template<class Item> void c_bind(Item& v,usize p,bool& sync) {
        auto& r=v.red;
        if (r.section) {
            emit("typedef __typeof__("); out.push_back(v.var); emit("[0]) "+v.type+";");
        }
        c_leaf(v.type,r.policy());
        if (r.section) c_section(v);
        String match="0";
        for (usize k=decls.size();k-- >0;) {
            const Decl& d=decls[k];
            if (d.op!=v.op || p>=d.stop) continue;
            r.custom=true;
            r.c_policies.push_back(k);
            sync|=d.uses_orig;
            match+=" || __builtin_types_compatible_p("+r.policy()+","+d.type+")";
        }
        if (builtin(v.op)<0) {
            if (!r.custom) fatal(v.var.loc(),"unknown OpenMP reduction identifier '{}'",v.op);
            emit("_Static_assert("+match+",\"no matching OpenMP reduction\");");
        } else if (r.custom)
            emit("typedef __typeof__(__builtin_choose_expr("+match+",0,*("+r.policy()+"*)0)) "+r.policy()+"_arith;");
    }
    template<class Item> void c_operation(const Item& v,bool init,const String& dst,const String& src,bool direct=false) {
        const auto& r=v.red;
        emit("{");
        if (r.custom) {
            emit("void* __ftl_out=("+dst+"); void* __ftl_in=("+src+");");
            for (usize k:r.c_policies) {
                const auto& d=decls[k];
                emit("if (__builtin_types_compatible_p("+r.policy()+","+d.type+")) {");
                if (d.exported) emit(d.type+(init?"_init":"_join")+"(__ftl_out,__ftl_in);");
                else c_expression(d,init);
                emit("} else ");
            }
        }
        emit("{");
        if (builtin(v.op)>=0) {
            String t=r.policy()+(r.custom?"_arith":"");
            String a=direct?dst:"(*("+t+"*)("+dst+"))",b=direct?src:"(*("+t+"*)("+src+"))";
            if (init) {
                if (v.op=="max" || v.op=="min") emit(a+omp_c_limit(t,v.op=="max"));
                else if (v.op=="&") emit(a+"=~("+t+")0;");
                else emit(a+(v.op=="*" || v.op=="&&"?"=1;":"=0;"));
            } else if (v.op=="max" || v.op=="min") emit("if ("+b+(v.op=="max"?">":"<")+a+") "+a+"="+b+";");
            else if (v.op=="&&" || v.op=="||") emit(a+"="+a+v.op+b+";");
            else emit(a+(v.op=="-"?"+":v.op)+"="+b+";");
        }
        emit("}}");
    }
    template<class Item> void c_reduce(const Item& v,bool init) {
        const auto& r=v.red;
        String t=r.policy(), var(interner().name(v.var.sym));
        if (init) {
            if (r.section) {
                emit("if ("+r.count()+">~0UL/sizeof("+t+") || "+r.lo()+">~0UL/sizeof("+t+")-"+r.count()+") __builtin_trap();");
                // Derive the row pointer from the captured object so a
                // variably modified row uses this worker's frozen stride.
                String bytes="("+r.lo()+"+"+r.count()+")*sizeof("+t+")";
                if (r.allocator.empty())
                    emit("void* "+r.storage()+"=__ftl_omp_c_red_alloc(_Alignof("+t+"),"+bytes+");");
                else {
                    String a="_Alignof("+t+")";
                    emit("void* "+r.storage()+"=omp_aligned_alloc("+a+">"+r.alignment+"?"+a+":"+r.alignment
                        +","+bytes+","+r.allocator+");");
                }
                emit("if (!"+r.storage()+") __builtin_trap(); __typeof__("+v.outside+") "+var+"="+r.storage()+";");
            } else emit(v.type+" "+var+";");
        }
        // A VLA typedef may refer to the enclosing function's bound. Its
        // private object has the captured bound of this worker.
        String n=r.section?r.count():"(sizeof("+var+")/sizeof("+t+"))";
        String index=r.section?r.lo()+"+__ftl_k":"__ftl_k";
        String priv="(("+t+"*)"+(r.section?r.storage():"&"+var)+"+"+index+")";
        String orig="(("+t+"*)"+v.outside+"+"+index+")";
        emit("for(unsigned long __ftl_k=0;__ftl_k<"+n+";++__ftl_k)");
        // Keep scalar references direct so the native SIMD pass sees an
        // induction reduction in a register rather than a stack alias.
        bool direct=!r.custom && !r.section;
        if (direct) {
            String select="__builtin_choose_expr(__builtin_types_compatible_p("+v.type+","+t+"),";
            priv=select+var+",*"+priv+")";
            orig=select+"*"+v.outside+",*"+orig+")";
        }
        c_operation(v,init,init?priv:orig,init?orig:priv,direct);
    }
    template<class Item> void c_scan_declare(const Item& v) {
        String s=v.red.storage();
        emit("_Static_assert(__builtin_types_compatible_p("+v.type+","+v.red.policy()+"),\"unsupported OpenMP inscan array\");");
        emit("struct "+s+" { "+v.type+" offset; "+v.type+"* values; unsigned long n; } "+s+"={*"+v.outside+",0,0};");
    }
    template<class Item> void c_scan_input(const Item& v) {
        emit(v.type);
        out.push_back(v.var);
        emit(";");
        c_operation(v,true,"&"+String(interner().name(v.var.sym)),v.outside);
    }
    template<class Item> void c_scan_push(const Item& v) {
        String s=v.red.storage(),arr=s+".values",n=s+".n",x(interner().name(v.var.sym));
        emit("if (!"+n+") { unsigned long __ftl_cap=__ftl_e-__ftl_b;"
             "if (__ftl_cap>~0UL/sizeof("+v.type+")) __builtin_trap();"
             +arr+"=__ftl_omp_c_red_alloc(_Alignof("+v.type+"),sizeof("+v.type+")*__ftl_cap);"
             "if (!"+arr+") __builtin_trap(); "+arr+"[0]="+x+"; } else {"
             +arr+"["+n+"]="+arr+"["+n+"-1];");
        c_operation(v,false,"&"+arr+"["+n+"]","&"+x);
        emit("} ++"+n+";");
    }
    template<class Item> void c_scan_finish(const Item& v,bool serial) {
        String s=v.red.storage();
        emit("{struct "+s+"* __ftl_row=&"+s+";");
        if (!serial)
            emit("unsigned long __ftl_team=omp_get_num_threads(); "
                 "struct "+s+"** __ftl_rows=GOMP_single_copy_start();"
                 "_Bool __ftl_owner=!__ftl_rows;"
                 "if (__ftl_owner){"
                 "__ftl_rows=__ftl_omp_c_red_alloc(_Alignof(void*),__ftl_team*sizeof(*__ftl_rows));"
                 "if (!__ftl_rows) __builtin_trap(); GOMP_single_copy_end(__ftl_rows); }"
                 "__ftl_rows[omp_get_thread_num()]=__ftl_row; GOMP_barrier();"
                 "if (__ftl_owner) for(unsigned long __ftl_t=0; __ftl_t<__ftl_team; ++__ftl_t){"
                 "__ftl_row=__ftl_rows[__ftl_t];");
        emit("__ftl_row->offset=*"+v.outside+";"
             "if (__ftl_row->n) {"+v.type+" __ftl_total=__ftl_row->values[__ftl_row->n-1];");
        c_operation(v,false,v.outside,"&__ftl_total");
        emit("}");
        if (!serial) emit("} GOMP_barrier(); if (__ftl_owner) __ftl_omp_c_red_free(__ftl_rows);");
        emit("}");
    }
    template<class Item> void c_scan_read(const Item& v,bool inclusive) {
        String s=v.red.storage(),result="__ftl_omp_result"+v.red.id;
        emit(v.type+" "+result+"="+s+".offset;");
        if (!inclusive) emit("if (__ftl_i!=__ftl_b)");
        c_operation(v,false,"&"+result,"&"+s+".values[__ftl_i-__ftl_b"+(inclusive?"":"-1")+"]");
        emit("const "+v.type);
        out.push_back(v.var);
        emit("="+result+";");
    }
