// MIT License, see LICENSE
// Included in OmpTargetPlan. GOMP_target_update_ext accepts contiguous
// ranges. Represent a strided section as a set of those ranges using the
// same checked descriptor allocation as an explicit iterator modifier.
    bool split_double_colon(Mapping& m,Vec<Token>& a,usize start,usize open) {
        int depth=0;
        for (usize j=0;j<a.size();++j) {
            Tok k=a[j].kind;
            depth+=(k==Tok::LParen || k==Tok::LBrack)-(k==Tok::RParen || k==Tok::RBrack);
            if (depth || k!=Tok::ColonColon) continue;
            // Leave qualified names to C++ name lookup. Whitespace between
            // the colons disambiguates [offset: :stride] in all cases.
            if (lex_options.cxx && j+1<a.size() && a[j+1].kind==Tok::Ident && (!j || a[j-1].kind==Tok::Ident)) continue;
            if (m.dims.empty()) m.object=Vec<Token>(in.begin()+start,in.begin()+open);
            m.dims.push_back({Vec<Token>(a.begin(),a.begin()+j),{},false,Vec<Token>(a.begin()+j+1,a.end())});
            return true;
        }
        return false;
    }
    void motion_sections() {
        auto strided=[](const Mapping& m) {
            return any_of(m.dims,[](const Section& d) { return !d.stride.empty(); });
        };
        for (const auto& g:iterated) for (const auto& m:g.items)
            if (strided(m)) fatal(loc,"explicit OpenMP iterator with array stride is not supported");
        auto split=[&](const Mapping& m) {
            if (strided(m)) return true;
            // Preserve the original single transfer for whole trailing rows.
            for (usize j=1;j<m.dims.size();++j) {
                const auto& d=m.dims[j];
                if (d.element || !d.low.empty() || !d.length.empty()) return true;
            }
            return false;
        };
        if (none_of(maps,split)) return;
        Vec<Mapping> ordinary;
        for (auto& m:maps) {
            if (!split(m)) {
                ordinary.push_back(std::move(m));
                continue;
            }
            if (!m.mapper.empty()) fatal(loc,"OpenMP mapper with a strided array of objects is not supported");
            motion_group(m);
        }
        maps=std::move(ordinary);
    }
    void motion_group(Mapping& m) {
        bool c=!lex_options.cxx;
        auto tokens=[&](const String& s) {
            usize start=out.size();
            emit(s);
            Vec<Token> result(out.begin()+start,out.end());
            out.resize(start);
            return result;
        };
        auto number=[&](const String& name,const Vec<Token>& value_tokens,String fallback) {
            emit(String(c ? "__auto_type " : "auto ")+name+"=");
            value(value_tokens,fallback);
            emit(";");
            if (c) emit(omp_c_integral(name));
            else emit("static_assert((std::is_integral_v<decltype("+name+")> || std::is_enum_v<decltype("+name+")>)"
                      " && sizeof("+name+")<=8,\"expected integral OpenMP array bound\");");
        };
        auto positive=[&](const Vec<Token>& expr,String name,bool allow_zero) {
            if (expr.empty()) return;
            String check=allow_zero ? ">=0" : ">0";
            emit(c ? "_Static_assert(!__builtin_constant_p(" : "static_assert(!__builtin_constant_p(");
            value(expr,"1");
            emit(") || ");
            value(expr,"1");
            emit(check+",\"invalid OpenMP target update length or stride\");"
                 "if (!("+name+check+")) __builtin_trap();");
        };
        IteratorMap group;
        String base="__ftl_motion_"+std::to_string(iterator_id++);
        emit(String(c ? "__auto_type " : "auto ")+base+"=(");
        copy(m.object);
        emit(")+0;");
        String item=base;
        Vec<Section> tail;
        for (usize j=0;j<m.dims.size();++j) {
            const auto& dim=m.dims[j];
            String n=base+"_"+std::to_string(j)+"_";
            auto array_base=[&]() {
                emit("(");
                copy(m.object);
                emit(")");
                for (usize k=0;k<j;++k) emit("[0]");
            };
            bool omitted=!dim.element && dim.length.empty();
            if (omitted || j) {
                if (c) {
                    emit("_Static_assert(!__builtin_types_compatible_p(__typeof__(");
                    array_base();
                    emit("),__typeof__(&");
                    array_base();
                    emit("[0])),");
                } else {
                    emit("static_assert(std::is_array_v<std::remove_reference_t<decltype(");
                    array_base();
                    emit(")>>,");
                }
                emit(omitted ? "\"OpenMP target pointer section requires a length\");"
                             : "\"OpenMP target update requires contiguous array dimensions\");");
            }
            number(n+"lo",dim.low,"0");
            number(n+"step",dim.stride,"1");
            positive(dim.stride,n+"step",false);
            if (omitted) {
                emit("unsigned long "+n+"extent=sizeof(");
                array_base();
                emit(")/sizeof(");
                array_base();
                emit("[0]); if ((unsigned long)"+n+"lo>"+n+"extent) __builtin_trap();"
                     "unsigned long "+n+"rest="+n+"extent-"+n+"lo;"
                     "unsigned long "+n+"len="+n+"rest/"+n+"step+("+n+"rest%"+n+"step!=0);");
            } else {
                number(n+"len",dim.length,"1");
                positive(dim.length,n+"len",true);
            }
            if (j+1==m.dims.size() && dim.stride.empty()) {
                // One transfer per selected row when its last dimension
                // is contiguous. Freeze all bounds even on an empty range.
                tail.push_back({tokens(n+"lo"),tokens(n+"len"),false});
                break;
            }
            MapIterator d;
            d.var=tokens(n+"i").front();
            d.name=n+"range_";
            d.type=tokens("unsigned long");
            d.hi=tokens(n+"len");
            group.dims.push_back(std::move(d));
            item+="["+n+"lo+"+n+"i*"+n+"step]";
        }
        m.object=tokens(item);
        m.dims=std::move(tail);
        group.items.push_back(std::move(m));
        iterated.push_back(std::move(group));
    }
