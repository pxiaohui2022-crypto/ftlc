// MIT License, see LICENSE
// Included in OmpTargetPlan. The OpenMP iterator modifier expands each locator
// over precisely the iterators used by that locator, not the entire clause.
    struct MapIterator {
        Token var;
        Vec<Token> type, lo, hi, step;
        String name;
    };
    struct IteratorMap {
        Vec<MapIterator> dims;
        Vec<Mapping> items;
    };
    Vec<IteratorMap> iterated;
    usize iterator_id = 0;

    static bool mentions(const Vec<Token>& expr, u32 sym) {
        Tok prev=Tok::Eof;
        for (const auto& t:expr) {
            if (t.kind==Tok::Ident && t.sym==sym && prev!=Tok::Dot && prev!=Tok::Arrow && prev!=Tok::ColonColon)
                return true;
            prev=t.kind;
        }
        return false;
    }
    static bool mentions(const Mapping& m, u32 sym) {
        if (mentions(m.object,sym)) return true;
        for (const auto& s:m.dims)
            if (mentions(s.low,sym) || mentions(s.length,sym)) return true;
        return false;
    }
    Vec<MapIterator> map_iterators() {
        Vec<MapIterator> dims;
        ++i;
        take(Tok::LParen);
        for (;;) {
            auto decl=expression(Tok::Assign,Tok::Comma);
            if (decl.back().kind!=Tok::Ident) fatal(loc,"expected OpenMP iterator identifier");
            Token var=decl.back();
            decl.pop_back();
            if (any_of(dims,[&](const auto& d) { return d.var.sym==var.sym; }))
                fatal(loc,"duplicate OpenMP iterator identifier");
            take(Tok::Assign);
            auto lower=expression(Tok::Colon,Tok::Comma);
            take(Tok::Colon);
            auto upper=expression(Tok::RParen,Tok::Comma);
            Vec<Token> step;
            int depth=0, pending=0;
            for (usize j=0;j<upper.size();++j) {
                Tok k=upper[j].kind;
                depth+=(k==Tok::LParen || k==Tok::LBrack)-(k==Tok::RParen || k==Tok::RBrack);
                if (depth) continue;
                if (k==Tok::Question) ++pending;
                if (k!=Tok::Colon) continue;
                if (pending) { --pending; continue; }
                if (!j || j+1==upper.size()) fatal(loc,"empty OpenMP iterator end or step");
                step=Vec<Token>(upper.begin()+j+1,upper.end());
                upper.resize(j);
                break;
            }
            dims.push_back({var,std::move(decl),std::move(lower),std::move(upper),std::move(step),
                            "__ftl_iter_"+std::to_string(iterator_id++)+"_"});
            if (at(i)!=Tok::Comma) break;
            ++i;
        }
        take(Tok::RParen);
        for (const auto& d:dims) for (const auto& v:dims)
            if (mentions(d.lo,v.var.sym) || mentions(d.hi,v.var.sym) || mentions(d.step,v.var.sym))
                fatal(loc,"OpenMP iterator in range specification");
        return dims;
    }
    void map_items(int kind, Vec<MapIterator> dims, String mapper, int transfer=-1, unsigned modifiers=0) {
        if (dims.empty()) {
            items(kind,maps,mapper,transfer,modifiers);
            return;
        }
        if (!mapper.empty()) fatal(loc,"OpenMP iterator combined with a mapper is not supported");
        IteratorMap group{std::move(dims),{}};
        items(kind,group.items,mapper,transfer,modifiers);
        iterated.push_back(std::move(group));
    }
    void iterator_range(const MapIterator& d) {
        bool c=!lex_options.cxx;
        const auto& n=d.name;
        emit("typedef ");
        if (d.type.empty()) emit("int");
        else copy(d.type);
        emit(n+"type; "+n+"type "+n+"lo=");
        value(d.lo,"0");
        emit("; "+n+"type "+n+"hi=");
        value(d.hi,"0");
        emit(String(c ? "; __auto_type " : "; auto ")+n+"step=");
        value(d.step,"1");
        emit(";");
        if (c) {
            emit(omp_c_integral(n+"lo",true));
            emit("_Static_assert(!__builtin_types_compatible_p("+n+"type*,const "+n+"type*),"
                 "\"const OpenMP iterator type\");");
            emit(omp_c_integral(n+"step"));
        } else {
            emit("static_assert((std::is_integral_v<"+n+"type> || std::is_pointer_v<"+n+"type>) && "
                 "!std::is_const_v<"+n+"type> && sizeof("+n+"type)<=8, \"invalid OpenMP iterator type\");"
                 "static_assert(std::is_integral_v<decltype("+n+"step)> && sizeof("+n+"step)<=8,"
                 "\"expected integral OpenMP iterator step\");");
        }
        if (!d.step.empty()) {
            emit(c ? "_Static_assert(!__builtin_constant_p(" : "static_assert(!__builtin_constant_p(");
            value(d.step,"1");
            emit(") || ");
            value(d.step,"1");
            emit("!=0, \"zero OpenMP iterator step\");");
        }
        // Subtract pointers in elements. Subtract integer endpoints in
        // unsigned arithmetic to avoid overflowing a signed difference.
        auto distance=[&](String a,String b) {
            if (!c) return "__ftl_omp_distance("+a+","+b+")";
            return "__builtin_choose_expr(__builtin_classify_type("+a+")==5,(unsigned long)("+b+"-"+a+"),"
                   "((unsigned long)"+b+"-(unsigned long)"+a+"))";
        };
        emit("if (!"+n+"step) __builtin_trap();"
             "unsigned long "+n+"stride="+n+"step>0?(unsigned long)"+n+"step:0UL-(unsigned long)"+n+"step;"
             "unsigned long "+n+"span="+n+"step>0?("+n+"lo<"+n+"hi?"+distance(n+"lo",n+"hi")+":0):"
             "("+n+"hi<"+n+"lo?"+distance(n+"hi",n+"lo")+":0);"
             "unsigned long "+n+"count="+n+"span/"+n+"stride+("+n+"span%"+n+"stride!=0);");
    }
    void open_iterator(const MapIterator& d) {
        const auto& n=d.name;
        emit("for (unsigned long "+n+"index=0;"+n+"index<"+n+"count;++"+n+"index) { "+n+"type");
        out.push_back(d.var);
        emit("=("+n+"type)("+n+"step>0?"+n+"lo+"+n+"index*"+n+"stride:"
             +n+"lo-"+n+"index*"+n+"stride);");
    }
    void allocate_iterator_maps(const String& fixed) {
        emit("unsigned long __ftl_capacity="+fixed+";");
        for (const auto& group:iterated) {
            for (const auto& d:group.dims) iterator_range(d);
            for (const auto& m:group.items) {
                emit("{ unsigned long __ftl_rows=1;");
                for (const auto& d:group.dims) if (mentions(m,d.var.sym)) {
                    String n=d.name+"count";
                    emit("if ("+n+" && __ftl_rows>~0UL/"+n+") __builtin_trap(); __ftl_rows*="+n+";");
                }
                emit("if (__ftl_rows>~0UL-__ftl_capacity) __builtin_trap(); __ftl_capacity+=__ftl_rows; }");
            }
        }
        emit("if (!__ftl_capacity) __ftl_capacity=1;"
             "unsigned long __ftl_row_bytes=sizeof(void*)+sizeof(unsigned long)+sizeof(unsigned short);"
             "if (__ftl_capacity>~0UL/__ftl_row_bytes) __builtin_trap();");
        emit(lex_options.cxx ? "__ftl_omp_iterator_storage __ftl_storage(__ftl_capacity*__ftl_row_bytes);"
                               "void** __ftl_map=(void**)__ftl_storage.ptr;"
                             : "void** __ftl_map=(void**)__ftl_omp_c_red_alloc(8,__ftl_capacity*__ftl_row_bytes);");
        emit("if (!__ftl_map) __builtin_trap();"
             "unsigned long* __ftl_sizes=(unsigned long*)(__ftl_map+__ftl_capacity);"
             "unsigned short* __ftl_kinds=(unsigned short*)(__ftl_sizes+__ftl_capacity);");
    }
    void expand_iterator_maps(const String& fixed) {
        emit("unsigned long __ftl_rows_used="+fixed+";");
        for (const auto& group:iterated) for (const auto& m:group.items) {
            emit("{");
            for (const auto& d:group.dims) if (mentions(m,d.var.sym)) open_iterator(d);
            mapping(m,"__ftl_rows_used");
            emit("++__ftl_rows_used;");
            for (const auto& d:group.dims) if (mentions(m,d.var.sym)) emit("}");
            emit("}");
        }
    }
    void free_iterator_maps() {
        if (!iterated.empty() && !lex_options.cxx) emit("__ftl_omp_c_red_free(__ftl_map);");
    }
