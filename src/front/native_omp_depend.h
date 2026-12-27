// MIT License, see LICENSE
// Tasks, taskwait and target directives pass the same dependence lists to
// libgomp. An iterator expands a list at encounter time, before submission.
template<class Emit> struct OmpDependPlan {
    const Vec<Token>& in;
    Vec<Token>& out;
    usize& i;
    SrcLoc loc;
    u32 end;
    Emit& emit;
    using Tokens = Vec<Token>;
    struct Iterator {
        Token var;
        Tokens type, lo, hi, step;
        String id;
    };
    struct Locator { Tokens item; Vec<Tokens> lengths; };
    enum Kind { Affinity, In, Out, Inout, Mutex, Set, Object };
    struct Clause {
        Kind kind;
        Vec<Iterator> iters;
        Vec<Locator> list;
    };
    Vec<Clause> clauses;
    bool dynamic = false;
    bool empty() const { return clauses.empty(); }
    Tok at(usize p) const { return p < in.size() ? in[p].kind : Tok::Eof; }
    bool word(StringView s) const { return at(i)==Tok::Ident && interner().name(in[i].sym)==s; }
    bool accept(Tok t) {
        if (at(i)!=t) return false;
        ++i;
        return true;
    }
    void take(Tok t) {
        if (!accept(t)) fatal(loc,"invalid OpenMP dependence syntax");
    }
    void append(const Tokens& v) const { out.insert(out.end(),v.begin(),v.end()); }
    Tokens argument(bool range=false) {
        usize start=i;
        int depth=0, ternary=0;
        for (;;) {
            Tok k=at(i);
            if (k==Tok::Eof || k==Tok::Semi || (k==Tok::Ident && in[i].sym==end))
                fatal(loc,"unterminated OpenMP dependence");
            if (!depth && (k==Tok::RParen || k==Tok::Comma || (range && k==Tok::Colon && !ternary))) break;
            if (k==Tok::Question) ++ternary;
            else if (k==Tok::Colon && ternary) --ternary;
            depth+=(k==Tok::LParen || k==Tok::LBrack)-(k==Tok::RParen || k==Tok::RBrack);
            if (depth<0) fatal(loc,"unbalanced OpenMP dependence");
            ++i;
        }
        if (i==start) fatal(loc,"empty OpenMP dependence");
        return Tokens(in.begin()+start,in.begin()+i);
    }
    Kind kind() {
        Kind k=word("in") ? In : word("out") ? Out : word("inout") ? Inout :
               word("mutexinoutset") ? Mutex : word("inoutset") ? Set : word("depobj") ? Object : Affinity;
        if (k==Affinity) fatal(loc,"unsupported OpenMP dependence type");
        ++i;
        return k;
    }
    Locator locator(Kind k) {
        Locator l{argument(),{}};
        auto& item=l.item;
        if (item.size()==1 && item[0].kind==Tok::Ident && interner().name(item[0].sym)=="omp_all_memory") {
            if (k!=Out && k!=Inout) fatal(loc,"OpenMP omp_all_memory requires out or inout");
            item.clear();
            return l;
        }
        // Dependences are identified by their first address. A colon
        // matching a conditional operator is not a section separator.
        Vec<int> ternary{0};
        for (usize p=0;p<item.size();++p) {
            auto t=item[p].kind;
            if (t==Tok::LBrack) ternary.push_back(0);
            else if (t==Tok::RBrack) {
                if (ternary.size()<2) fatal(loc,"unbalanced OpenMP dependence");
                ternary.pop_back();
            } else if (t==Tok::Question) ++ternary.back();
            else if (t==Tok::Colon && ternary.back()) --ternary.back();
            else if (t==Tok::Colon) {
                if (ternary.size()!=2 || k==Object) fatal(loc,"invalid OpenMP dependence section");
                usize stop=p+1;
                int depth=0, cond=0;
                for (;stop<item.size();++stop) {
                    Tok q=item[stop].kind;
                    if (!depth && q==Tok::RBrack) break;
                    if (q==Tok::Question) ++cond;
                    if (q==Tok::Colon && !cond--) fatal(loc,"invalid OpenMP dependence section stride");
                    depth+=(q==Tok::LBrack)-(q==Tok::RBrack);
                }
                if (stop==item.size() || stop==p+1 || (stop==p+2 && item[p+1].kind==Tok::IntLit && item[p+1].ival<=0))
                    fatal(loc,"invalid OpenMP dependence section length");
                l.lengths.emplace_back(item.begin()+p+1,item.begin()+stop);
                if (item[p-1].kind==Tok::LBrack) {
                    item[p].kind=Tok::IntLit;
                    item[p++].ival=0;
                }
                item.erase(item.begin()+p,item.begin()+stop);
                --p;
            }
        }
        return l;
    }
    void iterators(Clause& c) {
        ++i;
        take(Tok::LParen);
        do {
            usize start=i;
            while (at(i)!=Tok::Assign) {
                if (at(i)==Tok::RParen || at(i)==Tok::Comma || at(i)==Tok::Eof || at(i)==Tok::Semi ||
                    (at(i)==Tok::Ident && in[i].sym==end)) fatal(loc,"expected OpenMP iterator declaration");
                ++i;
            }
            if (i==start || at(i-1)!=Tok::Ident) fatal(loc,"expected OpenMP iterator name");
            Token v=in[i-1];
            for (auto& it:c.iters) if (it.var.sym==v.sym) fatal(loc,"repeated OpenMP iterator");
            Iterator it{v,Tokens(in.begin()+start,in.begin()+i-1),{},{},{},
                        "__ftl_it"+std::to_string(clauses.size())+"_"+std::to_string(c.iters.size())};
            ++i;
            it.lo=argument(true);
            take(Tok::Colon);
            it.hi=argument(true);
            if (accept(Tok::Colon)) it.step=argument(true);
            c.iters.push_back(std::move(it));
        } while (accept(Tok::Comma));
        take(Tok::RParen);
        for (const auto& a:c.iters) for (const auto& b:c.iters)
            for (auto* range:{&a.lo,&a.hi,&a.step}) for (const Token& t:*range)
                if (t.kind==Tok::Ident && t.sym==b.var.sym) fatal(t.loc(),"OpenMP iterator in range expression");
    }
    void parse(bool wait=false, bool affinity=false) {
        take(Tok::LParen);
        Clause c{Affinity,{},{}};
        if (word("iterator") && at(i+1)==Tok::LParen) {
            iterators(c);
            take(affinity ? Tok::Colon : Tok::Comma);
            if (!affinity) dynamic=true;
        }
        if (!affinity) {
            c.kind=kind();
            if (wait && c.kind==Mutex) fatal(loc,"OpenMP taskwait cannot use mutexinoutset");
            take(Tok::Colon);
        }
        do { c.list.push_back(locator(c.kind)); } while (accept(Tok::Comma));
        take(Tok::RParen);
        clauses.push_back(std::move(c));
    }
    void address(const Tokens& v) const {
        if (v.empty()) { emit("(void*)0"); return; }
        emit(lex_options.cxx ? "__ftl_omp_address((" : "&(");
        append(v);
        emit(lex_options.cxx ? "))" : ")");
    }
    void check(const Locator& l) const {
        for (const auto& n:l.lengths) {
            if (lex_options.cxx) emit("static_assert(std::is_integral_v<std::remove_reference_t<decltype((");
            else emit("_Static_assert(__builtin_classify_type((");
            append(n);
            emit(lex_options.cxx ? "))>>,\"expected integral OpenMP dependence length\");"
                                 : "))==1,\"expected integral OpenMP dependence length\");");
        }
    }
    void object(const Tokens& v) const {
        emit(lex_options.cxx ? "static_assert(std::is_same_v<decltype(" :
                              "_Static_assert(__builtin_types_compatible_p(__typeof__(");
        address(v);
        emit(lex_options.cxx ? "),omp_depend_t*> && sizeof(omp_depend_t)==2*sizeof(void*),"
                             : "),omp_depend_t*) && sizeof(omp_depend_t)==2*sizeof(void*),");
        emit("\"expected an OpenMP depend object\");");
    }
    void depobj() {
        take(Tok::LParen);
        Tokens obj=argument();
        take(Tok::RParen);
        emit("{");
        object(obj);
        emit("omp_depend_t* __ftl_obj=");
        address(obj);
        emit(";");
        if (word("destroy")) {
            ++i;
            if (accept(Tok::LParen)) {
                Tokens v=argument();
                take(Tok::RParen);
                if (v.size()!=obj.size()) fatal(loc,"mismatched OpenMP destroy operand");
                for (usize k=0;k<v.size();++k)
                    if (v[k].kind!=obj[k].kind || (v[k].kind==Tok::Ident && v[k].sym!=obj[k].sym)
                        || (v[k].kind==Tok::IntLit && v[k].ival!=obj[k].ival))
                        fatal(loc,"mismatched OpenMP destroy operand");
            }
            emit("void* __ftl_kind=(void*)-1;");
        } else {
            bool init=word("depend");
            if (!init && !word("update")) fatal(loc,"expected OpenMP depobj depend, update or destroy");
            ++i;
            take(Tok::LParen);
            Kind k=kind();
            if (k==Object) fatal(loc,"nested OpenMP depend object");
            if (init) {
                take(Tok::Colon);
                auto l=locator(k);
                check(l);
                emit("void* __ftl_location=(void*)");
                address(l.item);
                emit("; __builtin_memcpy(__ftl_obj,&__ftl_location,sizeof(void*));");
            }
            take(Tok::RParen);
            emit("void* __ftl_kind=(void*)"+std::to_string(unsigned(k))+";");
        }
        if (at(i)!=Tok::Ident || in[i].sym!=end) fatal(loc,"unexpected OpenMP depobj clause");
        ++i;
        emit("__builtin_memcpy((char*)__ftl_obj+sizeof(void*),&__ftl_kind,sizeof(void*)); }");
    }
    void bounds(const Iterator& it) const {
        String p=it.id;
        emit("typedef ");
        if (it.type.empty()) emit("int");
        else append(it.type);
        emit(p+"_T; "+p+"_T "+p+"_lo=(");
        append(it.lo);
        emit("), "+p+"_hi=(");
        append(it.hi);
        emit(lex_options.cxx ? "); const auto " : "); __auto_type ");
        emit(p+"_step=(");
        if (it.step.empty()) emit("1");
        else append(it.step);
        emit(");");
        if (lex_options.cxx)
            emit("static_assert((std::is_integral_v<"+p+"_T> || std::is_pointer_v<"+p+"_T>) && "
                 "std::is_integral_v<decltype("+p+"_step)>,\"invalid OpenMP iterator type\");");
        else emit(omp_c_integral(p+"_lo",true)+omp_c_integral(p+"_step"));
        if (it.step.size()==1 && it.step[0].kind==Tok::IntLit && !it.step[0].ival)
            fatal(loc,"OpenMP iterator step is zero");
        emit("if (!"+p+"_step) __builtin_trap();");
    }
    void start(const Iterator& it) const {
        String p=it.id;
        emit("for (" + p + "_T");
        out.push_back(it.var);
        emit("="+p+"_lo; "+p+"_step>0 ?");
        out.push_back(it.var);
        emit("<"+p+"_hi :");
        out.push_back(it.var);
        emit(">"+p+"_hi;");
        out.push_back(it.var);
        emit("+="+p+"_step) {");
    }
    void prepare() const {
        usize total=0, nsets=0;
        bool extended=dynamic || any_of(clauses,[](const Clause& c) {
            return c.kind==Object || c.kind==Mutex || c.kind==Set;
        });
        // In libgomp's extended ABI the ordinary out list is copied as
        // addresses. Only the omp_depend_t list recognizes a null out
        // address as omp_all_memory. Keep a mixed list in one iterator.
        auto pairs=[&](const Clause& c) {
            return c.kind==Set || (extended && any_of(c.list,[](const Locator& l) { return l.item.empty(); }));
        };
        for (const auto& c:clauses) {
            if (c.kind==Affinity) {
                // libgomp has no task-affinity placement parameter. As
                // with GCC, type-check the hint without evaluating it.
                emit("if (0) {");
                for (const auto& it:c.iters) { bounds(it); start(it); }
                for (const auto& l:c.list) {
                    check(l);
                    emit("(void)sizeof(");
                    address(l.item);
                    emit(");");
                }
                for (usize k=0;k<c.iters.size();++k) emit("}");
                emit("}");
                continue;
            }
            if (c.iters.empty()) {
                total+=c.list.size();
                if (pairs(c)) nsets+=c.list.size();
            }
        }
        if (!total && !dynamic) return;
        usize header=extended ? 5 : 2;
        if (dynamic) {
            emit("unsigned long __ftl_dep_n="+std::to_string(total)+", __ftl_dep_sets="+std::to_string(nsets)+";");
            for (const auto& c:clauses) if (c.kind!=Affinity && !c.iters.empty()) {
                for (const auto& it:c.iters) bounds(it);
                emit("{unsigned long __ftl_qty="+std::to_string(c.list.size())+";");
                // Compute the extent without evaluating the range twice or
                // enumerating an unbounded dimension just to size scratch.
                for (const auto& it:c.iters) {
                    String p=it.id;
                    auto distance=[&](String a,String b) {
                        if (lex_options.cxx) return "__ftl_omp_distance("+a+","+b+")";
                        return "__builtin_choose_expr(__builtin_classify_type("+a+")==5,(unsigned long)("
                             + b+"-"+a+"),(unsigned long)"+b+"-(unsigned long)"+a+")";
                    };
                    String lo=p+"_lo", hi=p+"_hi";
                    emit("{unsigned long __ftl_span="+p+"_step>0 ? ("+lo+"<"+hi+" ? "+distance(lo,hi)+":0)"
                         " : ("+hi+"<"+lo+" ? "+distance(hi,lo)+":0);"
                         "unsigned long __ftl_stride="+p+"_step>0 ? (unsigned long)"+p+"_step : 0UL-(unsigned long)"+p+"_step;"
                         "unsigned long __ftl_dim=__ftl_span/__ftl_stride+(__ftl_span%__ftl_stride!=0);"
                         "if (__ftl_dim && __ftl_qty>~0UL/__ftl_dim) __builtin_trap();"
                         "__ftl_qty*=__ftl_dim; }");
                }
                emit("if (__ftl_qty>~0UL-__ftl_dep_n) __builtin_trap(); __ftl_dep_n+=__ftl_qty;");
                if (pairs(c)) emit("__ftl_dep_sets+=__ftl_qty;");
                emit("}");
            }
            emit("if (__ftl_dep_n>(~0UL/sizeof(void*)-5)/3) __builtin_trap();"
                 "unsigned long __ftl_words=5+__ftl_dep_n+2*__ftl_dep_sets;"
                 "void* __ftl_small[32]; void** __ftl_deps=__ftl_small;"
                 "if (__ftl_words>32) __ftl_deps=(void**)");
            emit(lex_options.cxx ? "__ftl_omp_red_alloc" : "__ftl_omp_c_red_alloc");
            emit("(sizeof(void*),sizeof(void*)*__ftl_words); if (!__ftl_deps) __builtin_trap();");
            if (lex_options.cxx) emit("__ftl_omp_dep_owner __ftl_dep_guard{__ftl_words>32 ? __ftl_deps : nullptr};");
        } else {
            emit("void* __ftl_deps["+std::to_string(header+total+nsets*2)+"];");
        }
        // Extended ABI: sentinel, total, out, mutex, in, then addresses.
        // The remaining entries point to two-word omp_depend_t records.
        String n=dynamic ? "__ftl_dep_n" : std::to_string(total);
        emit("unsigned long __ftl_pos_deps="+std::to_string(header)+";");
        if (extended) emit("__ftl_deps[0]=(void*)0; __ftl_deps[1]=(void*)"+n+";");
        else emit("__ftl_deps[0]=(void*)"+n+";");
        if (nsets || dynamic) emit("unsigned long __ftl_pair="+std::to_string(header)+"+"+n+";");
        for (int bucket=0;bucket<4;++bucket) {
            if (!extended && bucket!=0 && bucket!=2) continue;
            if (extended && bucket==1) emit("unsigned long __ftl_prev=__ftl_pos_deps;");
            for (const auto& c:clauses) {
                if (c.kind==Affinity) continue;
                bool pair=pairs(c);
                int b=pair || c.kind==Object ? 3 : c.kind==In ? 2 : c.kind==Mutex ? 1 : 0;
                if (b!=bucket) continue;
                for (const auto& it:c.iters) start(it);
                for (const auto& l:c.list) {
                    check(l);
                    if (c.kind==Object) object(l.item);
                    if (pair) emit("__ftl_deps[__ftl_pos_deps++]=__ftl_deps+__ftl_pair;"
                                          "__ftl_deps[__ftl_pair++]=(void*)");
                    else emit("__ftl_deps[__ftl_pos_deps++]=(void*)");
                    address(l.item);
                    emit(";");
                    if (pair) emit("__ftl_deps[__ftl_pair++]=(void*)"+std::to_string(unsigned(c.kind))+";");
                }
                for (usize k=0;k<c.iters.size();++k) emit("}");
            }
            if (bucket==0) emit(extended ? "__ftl_deps[2]=(void*)(__ftl_pos_deps-5);"
                                       : "__ftl_deps[1]=(void*)(__ftl_pos_deps-2);");
            if (bucket==1) emit("__ftl_deps[3]=(void*)(__ftl_pos_deps-__ftl_prev); __ftl_prev=__ftl_pos_deps;");
            if (bucket==2 && extended) emit("__ftl_deps[4]=(void*)(__ftl_pos_deps-__ftl_prev);");
        }
    }
    void finish() const {
        if (dynamic && !lex_options.cxx) emit("if (__ftl_words>32) __ftl_omp_c_red_free(__ftl_deps);");
    }
};
