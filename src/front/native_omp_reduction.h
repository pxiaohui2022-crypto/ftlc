// MIT License, see LICENSE
// Lexical lowering of OpenMP reductions. Type selection and all initializer
// and combiner expressions are handled by the ordinary C++ front end.
static constexpr StringView omp_reduction_prelude = R"(
template<int Op, class T> struct __ftl_omp_builtin_red {
    static T __ftl_init(T&) {
        static_assert(Op >= 0, "no matching OpenMP reduction for this type");
        static_assert(std::is_arithmetic_v<T>, "expected an arithmetic OpenMP reduction type");
        if constexpr (Op==1 || Op==5) return T(1);
        else if constexpr (Op==3) return (T)~T(0);
        else if constexpr (Op==7) return std::numeric_limits<T>::lowest();
        else if constexpr (Op==8) return std::numeric_limits<T>::max();
        else return T(0);
    }
    static void __ftl_join(T& a,T& b) {
        static_assert(Op >= 0, "no matching OpenMP reduction for this type");
        static_assert(std::is_arithmetic_v<T>, "expected an arithmetic OpenMP reduction type");
        if constexpr (Op==0) a+=b;
        else if constexpr (Op==1) a*=b;
        else if constexpr (Op==2) a|=b;
        else if constexpr (Op==3) a&=b;
        else if constexpr (Op==4) a^=b;
        else if constexpr (Op==5) a=a&&b;
        else if constexpr (Op==6) a=a||b;
        else if constexpr (Op==7) { if (b>a) a=b; }
        else if constexpr (Op==8) { if (b<a) a=b; }
    }
};
template<class R, class T> static void __ftl_omp_red_init(T& dst,T& src) {
    if constexpr (std::is_array_v<T>) {
        for (unsigned long j=0;j<sizeof(T)/sizeof(dst[0]);++j) __ftl_omp_red_init<R>(dst[j],src[j]);
    } else dst=R::__ftl_init(src);
}
template<class R, class T> static void __ftl_omp_red_join(T& dst,T& src) {
    if constexpr (std::is_array_v<T>) {
        for (unsigned long j=0;j<sizeof(T)/sizeof(dst[0]);++j) __ftl_omp_red_join<R>(dst[j],src[j]);
    } else R::__ftl_join(dst,src);
}
template<class T,class R> struct __ftl_omp_red_value {
    T value;
    __ftl_omp_red_value(T& src) : value(R::__ftl_init(src)) {}
};
template<class R,class T> static void __ftl_omp_red_construct(T& dst,T& src) {
    if constexpr (std::is_array_v<T>) {
        for(unsigned long j=0;j<sizeof(T)/sizeof(dst[0]);++j) __ftl_omp_red_construct<R>(dst[j],src[j]);
    } else ::new((void*)&dst) T(R::__ftl_init(src));
}
template<class T> static void __ftl_omp_red_destroy(T& a) {
    if constexpr (std::is_array_v<T>) {
        for(unsigned long j=sizeof(T)/sizeof(a[0]);j>0;--j) __ftl_omp_red_destroy(a[j-1]);
    } else a.~T();
}
template<class T,unsigned long N,class R> struct __ftl_omp_red_value<T[N],R> {
    alignas(T) unsigned char raw[sizeof(T)*N];
    T (&value)[N];
    __ftl_omp_red_value(T (&src)[N]) : value(*(T(*)[N])raw) { __ftl_omp_red_construct<R>(value,src); }
    ~__ftl_omp_red_value() { __ftl_omp_red_destroy(value); }
};
// Keep the private pointer based at the first element of a real allocation.
// A pointer biased to before the allocation is invalid even if users only
// subscript the listed section. Construct and destroy just the listed elements.
template<class T,class R> struct __ftl_omp_red_section {
    T* data;
    unsigned long first, last;
    __ftl_omp_red_section(T* src,unsigned long lo,unsigned long count) : first(lo),last(lo+count) {
        if (last<=lo || last>~0UL/sizeof(T)) __builtin_trap();
        data=(T*)__ftl_omp_red_alloc(alignof(T),last*sizeof(T));
        if (!data) __builtin_trap();
        for(unsigned long j=first;j<last;++j) __ftl_omp_red_construct<R>(data[j],src[j]);
    }
    void join(T* dst) {
        for(unsigned long j=first;j<last;++j) __ftl_omp_red_join<R>(dst[j],data[j]);
    }
    ~__ftl_omp_red_section() {
        for(unsigned long j=last;j>first;--j) __ftl_omp_red_destroy(data[j-1]);
        __ftl_omp_red_free(data);
    }
};
// Each rank keeps its chunk's prefixes. Only its final total crosses the
// thread boundary. Combining those totals in rank order also preserves the
// logical order for non-commutative associative combiners.
template<class T,class R,bool Parallel> struct __ftl_omp_scan {
    T offset;
    T* values;
    unsigned long n;
    __ftl_omp_scan(T& orig) : offset(orig),values(nullptr),n(0) {}
    ~__ftl_omp_scan() {
        while (n) values[--n].~T();
        if (values) __ftl_omp_red_free(values);
    }
    void push(T& v,unsigned long capacity) {
        if (!n) {
            if (!capacity || capacity>~0UL/sizeof(T)) __builtin_trap();
            values=(T*)__ftl_omp_red_alloc(alignof(T),sizeof(T)*capacity);
            if (!values) __builtin_trap();
            ::new((void*)values) T(v);
        } else {
            ::new((void*)(values+n)) T(values[n-1]);
            R::__ftl_join(values[n],v);
        }
        ++n;
    }
    void prefix(T& orig) {
        offset=orig;
        if (n) {
            T total=values[n-1];
            R::__ftl_join(orig,total);
        }
    }
    void finish(T& orig) {
        if constexpr (Parallel) {
            using Row=__ftl_omp_scan<T,R,Parallel>*;
            unsigned long team=omp_get_num_threads();
            Row* rows=(Row*)GOMP_single_copy_start();
            bool owner=!rows;
            if (owner) {
                rows=(Row*)__ftl_omp_red_alloc(alignof(Row),team*sizeof(Row));
                if (!rows) __builtin_trap();
                GOMP_single_copy_end(rows);
            }
            rows[omp_get_thread_num()]=this;
            GOMP_barrier();
            if (owner) for(unsigned long k=0;k<team;++k) rows[k]->prefix(orig);
            GOMP_barrier();
            if (owner) __ftl_omp_red_free(rows);
        } else prefix(orig);
    }
    void read(T& result,unsigned long count) {
        if (count) R::__ftl_join(result,values[count-1]);
    }
};
)";

template<class Emit> static void omp_reduction_runtime(Emit& emit) {
    if (lex_options.native_omp) emit(R"(
extern "C" void* omp_aligned_alloc(unsigned long,unsigned long,unsigned long) noexcept;
extern "C" void omp_free(void*,unsigned long) noexcept;
static void* __ftl_omp_red_alloc(unsigned long a,unsigned long n) { return omp_aligned_alloc(a,n,1); }
static void __ftl_omp_red_free(void* p) { omp_free(p,1); }
)");
    else emit(R"(
extern "C" void* aligned_alloc(unsigned long,unsigned long) noexcept;
extern "C" void free(void*) noexcept;
static void* __ftl_omp_red_alloc(unsigned long a,unsigned long n) { return aligned_alloc(a,n); }
static void __ftl_omp_red_free(void* p) { free(p); }
)");
    emit(omp_reduction_prelude);
}

struct OmpRedItem {
    Vec<Token> lower, length;
    bool section = false, custom = false;
    String id;
    String policy() const { return "__ftl_omp_red" + id; }
    String lo() const { return "__ftl_omp_lo_red" + id; }
    String count() const { return "__ftl_omp_len_red" + id; }
    String storage() const { return "__ftl_omp_storage_red" + id; }
};

template<class Emit> struct OmpReductions {
    const Vec<Token>& in;
    Vec<Token>& out;
    u32 end;
    Emit& emit;
    struct Decl {
        String op, type;
        usize stop;
        bool uses_orig;
    };
    Vec<Decl> decls;
    Tok at(usize p) const { return p<in.size() ? in[p].kind : Tok::Eof; }
    bool word(usize p, StringView s) const {
        return at(p)==Tok::Ident && interner().name(in[p].sym)==s;
    }
    bool done(usize p) const { return at(p)==Tok::Ident && in[p].sym==end; }
    void copy(const Vec<Token>& tokens) { out.insert(out.end(),tokens.begin(),tokens.end()); }
    void require(usize& p, Tok t, SrcLoc loc) {
        if (at(p)!=t || done(p)) fatal(loc,"malformed OpenMP reduction");
        ++p;
    }
    String identifier(usize& p, SrcLoc loc) {
        if (at(p)==Tok::Ident && !done(p)) return String(interner().name(in[p++].sym));
        switch (at(p++)) {
            case Tok::Plus: return "+";
            case Tok::Minus: return "-";
            case Tok::Star: return "*";
            case Tok::Pipe: return "|";
            case Tok::Amp: return "&";
            case Tok::Caret: return "^";
            case Tok::AmpAmp: return "&&";
            case Tok::PipePipe: return "||";
            default: fatal(loc, "invalid OpenMP reduction identifier");
        }
    }
    int builtin(StringView name) const {
        static constexpr StringView ops[]={"+","*","|","&","^","&&","||","max","min"};
        if (name=="-") return 0;
        for (int i=0;i<9;++i) if (ops[i]==name) return i;
        return -1;
    }
    Vec<Token> read(usize& p, Tok delimiter, SrcLoc loc, bool type=false) {
        usize start=p;
        int d=0, angle=0;
        while (!done(p) && at(p)!=Tok::Eof) {
            Tok k=at(p);
            if (!d && !angle && (k==delimiter || (type && k==Tok::Comma))) break;
            if (type && !d) angle+=k==Tok::Lt ? 1 : k==Tok::Gt ? -1 : k==Tok::Shr ? -2 : 0;
            d+=k==Tok::LBrace || k==Tok::LParen || k==Tok::LBrack ? 1
                : k==Tok::RBrace || k==Tok::RParen || k==Tok::RBrack ? -1 : 0;
            if (d<0 || angle<0 || k==Tok::Semi) fatal(loc,"malformed OpenMP reduction expression");
            ++p;
        }
        if (at(p)==Tok::Eof || done(p) || start==p) fatal(loc,"missing OpenMP reduction expression");
        return Vec<Token>(in.begin()+start,in.begin()+p);
    }
    void declare(usize& p, SrcLoc loc) {
        require(p,Tok::LParen,loc);
        String op=identifier(p,loc);
        require(p,Tok::Colon,loc);
        Vec<Vec<Token>> types;
        for (;;) {
            types.push_back(read(p,Tok::Colon,loc,true));
            if (at(p)!=Tok::Comma) break;
            ++p;
        }
        require(p,Tok::Colon,loc);
        Vec<Token> join=read(p,Tok::RParen,loc);
        ++p;
        Vec<Token> init;
        if (word(p,"initializer")) {
            ++p;
            require(p,Tok::LParen,loc);
            init=read(p,Tok::RParen,loc);
            ++p;
        }
        if (!done(p)) fatal(loc,"unexpected OpenMP declare reduction clause");
        ++p;
        auto refers = [](const Vec<Token>& v,StringView s) {
            for (const Token& t:v) if (t.kind==Tok::Ident && interner().name(t.sym)==s) return true;
            return false;
        };
        if (!init.empty() && !refers(init,"omp_priv")) fatal(loc,"initializer must initialize omp_priv");
        if (refers(join,"omp_priv") || refers(join,"omp_orig") || refers(init,"omp_in") || refers(init,"omp_out"))
            fatal(loc,"invalid special variable in OpenMP reduction");
        // Check variable references at name resolution. Function names, types
        // and enumerators in the same expression are ordinary C++ lookups.
        for (auto expr:{&join,&init}) for (auto& t:*expr) if (t.kind==Tok::Ident) {
            StringView s=interner().name(t.sym);
            if (s!="omp_priv" && s!="omp_orig" && s!="omp_in" && s!="omp_out") t.suffix |= SufOmpReduction;
        }
        usize stop=p;
        for (int d=0;stop<in.size();++stop) {
            if (at(stop)==Tok::LBrace) ++d;
            if (at(stop)==Tok::RBrace && --d<0) break;
        }
        for (const auto& type:types) {
            String name="__ftl_omp_policy_" + std::to_string(decls.size());
            emit("struct "+name+" { using __type = ");
            copy(type);
            emit("; static_assert(!std::is_array_v<__type> && !std::is_reference_v<__type> "
                 "&& std::is_object_v<__type> && std::is_same_v<__type,std::remove_cv_t<__type>>, "
                 "\"invalid OpenMP reduction type\");");
            if (builtin(op)>=0)
                emit("static_assert(!std::is_arithmetic_v<__type>,\"predefined OpenMP reduction\");");
            for (const auto& old:decls) if (old.op==op && old.stop==stop)
                emit("static_assert(!std::is_same_v<__type,"+old.type+"::__type>,\"duplicate OpenMP reduction\");");
            emit("static __type __ftl_init(__type& omp_orig) { (void)omp_orig; __type ");
            if (init.empty()) emit("omp_priv{}");
            else if (init[0].kind==Tok::Ident && interner().name(init[0].sym)=="omp_priv") copy(init);
            else { emit("omp_priv;"); copy(init); }
            emit("; return omp_priv; } static void __ftl_join(__type& omp_out,__type& omp_in) {");
            copy(join);
            emit("; } };");
            decls.push_back({op,name,stop,refers(init,"omp_orig")});
        }
    }
    void section(OmpRedItem& r, usize& p, SrcLoc loc) {
        r.section=true;
        ++p;
        if (at(p)!=Tok::Colon) r.lower=read(p,Tok::Colon,loc);
        require(p,Tok::Colon,loc);
        if (at(p)!=Tok::RBrack) r.length=read(p,Tok::RBrack,loc);
        require(p,Tok::RBrack,loc);
        if (r.length.size()==1 && r.length[0].kind==Tok::IntLit && r.length[0].ival==0)
            fatal(loc,"zero-length OpenMP reduction section");
        for (auto part:{&r.lower,&r.length})
            if (part->size()==2 && (*part)[0].kind==Tok::Minus && (*part)[1].kind==Tok::IntLit)
                fatal(loc,"negative OpenMP reduction section bound");
        if (at(p)==Tok::LBrack) fatal(loc,"unsupported multidimensional OpenMP reduction section");
    }
    template<class Item> void bind(Item& v, usize p, bool& sync) {
        auto& r=v.red;
        String elem="__ftl_omp_element"+r.id;
        if (r.section) {
            emit("auto* "+v.outside+" = "); out.push_back(v.var); emit(";");
            emit("using "+v.type+" = std::remove_reference_t<decltype("+v.outside+"[0])>;");
            emit("const unsigned long "+r.lo()+" = (");
            if (r.lower.empty()) emit("0"); else copy(r.lower);
            emit("); const unsigned long "+r.count()+" = (");
            if (r.length.empty()) {
                emit("std::extent_v<std::remove_reference_t<decltype("); out.push_back(v.var);
                emit(")>> - "+r.lo());
            } else copy(r.length);
            emit(");");
            emit("if (!"+r.count()+" || "+r.count()+" > ~0UL-"+r.lo()+") __builtin_trap();");
            if (r.length.empty()) {
                emit("static_assert(std::is_array_v<std::remove_reference_t<decltype("); out.push_back(v.var);
                emit(")>>,\"missing length of pointer section\");");
            }
        }
        emit("using "+elem+" = std::remove_all_extents_t<"+v.type+">;");
        String policy="__ftl_omp_builtin_red<"+std::to_string(builtin(v.op))+","+elem+">";
        for (const auto& d:decls) if (d.op==v.op && p<d.stop) {
            policy="std::conditional_t<std::is_same_v<"+elem+","+d.type+"::__type>,"+d.type+","+policy+">";
            r.custom=true;
            sync |= d.uses_orig;
        }
        if (!r.custom && builtin(v.op)<0) fatal(v.var.loc(),"unknown OpenMP reduction identifier '{}'",v.op);
        emit("using "+r.policy()+" = "+policy+";");
    }
    template<class Item> void init(const Item& v) {
        const auto& r=v.red;
        if (r.section) {
            emit("__ftl_omp_red_section<"+v.type+","+r.policy()+"> "+r.storage()+
                "("+v.outside+","+r.lo()+","+r.count()+"); auto* ");
            out.push_back(v.var);
            emit(" = "+r.storage()+".data;");
            return;
        }
        if (r.custom) {
            emit("__ftl_omp_red_value<"+v.type+","+r.policy()+"> "+r.storage()+"(*"+v.outside+"); auto&");
            out.push_back(v.var);
            emit(" = "+r.storage()+".value;");
            return;
        }
        emit(v.type);
        out.push_back(v.var);
        emit("{};");
        if (builtin(v.op)==1 || builtin(v.op)==3 || builtin(v.op)==5 || builtin(v.op)>=7) {
            emit("__ftl_omp_red_init<"+r.policy()+">("); out.push_back(v.var); emit(",*"+v.outside+");");
        }
    }
    template<class Item> void combine(const Item& v) {
        const auto& r=v.red;
        if (r.section) emit(r.storage()+".join("+v.outside+");");
        else {
            emit("__ftl_omp_red_join<"+r.policy()+">(*"+v.outside+",");
            out.push_back(v.var); emit(");");
        }
    }
    template<class Plan,class Item,class Body,class Last>
    void scan(usize& i,usize after,Plan& plan,const Vec<Item>& items,Body body,Last last) {
        SrcLoc loc=in[i].loc();
        usize mark=0;
        int depth=0;
        for (usize k=i+1;k<after-1;++k) {
            if (at(k)==Tok::LBrace) ++depth;
            if (at(k)==Tok::RBrace) --depth;
            if (!depth && word(k,"__ftl.omp.begin") && word(k+1,"scan")) {
                if (mark) fatal(in[k].loc(),"duplicate OpenMP scan directive");
                mark=k;
            }
        }
        if (!mark) fatal(loc,"missing OpenMP scan directive");
        usize p=mark+2;
        bool inclusive=word(p,"inclusive");
        if (!inclusive && !word(p,"exclusive")) fatal(loc,"expected inclusive or exclusive on OpenMP scan");
        ++p;
        require(p,Tok::LParen,loc);
        UnorderedSet<u32> listed;
        for (;;) {
            if (at(p)!=Tok::Ident || !listed.insert(in[p].sym).second) fatal(loc,"invalid OpenMP scan variable");
            ++p;
            if (at(p)!=Tok::Comma) break;
            ++p;
        }
        require(p,Tok::RParen,loc);
        if (!done(p)) fatal(loc,"unexpected clause on OpenMP scan");
        ++p;
        for (const auto& v:items) if (!v.red.id.empty()) {
            if (v.red.section) fatal(loc,"unsupported OpenMP inscan array section");
            if (!listed.erase(v.var.sym)) fatal(loc,"missing OpenMP inscan variable");
            emit("static_assert(!std::is_array_v<"+v.type+">,\"unsupported OpenMP inscan array\");");
            emit("__ftl_omp_scan<"+v.type+","+v.red.policy()+","+(plan.serial?"false":"true")+"> "
                 +v.red.storage()+"(*"+v.outside+");");
        }
        if (!listed.empty()) fatal(loc,"OpenMP scan list must match inscan reductions");
        // Request the logical induction variable even on unit-stride loops.
        // Declare and partition the iteration space just once for both passes.
        bool copy_last=plan.lastprivate;
        plan.lastprivate=true;
        plan.open();
        for (const auto& v:items) if (!v.red.id.empty()) {
            String input="__ftl_omp_input"+v.red.id;
            emit("__ftl_omp_red_value<"+v.type+","+v.red.policy()+"> "+input+"(*"+v.outside+"); auto&");
            out.push_back(v.var);
            emit("="+input+".value;");
        }
        emit("{");
        if (inclusive) body(i+1,mark); else body(p,after-1);
        emit("}");
        for (const auto& v:items) if (!v.red.id.empty()) {
            emit(v.red.storage()+".push(");
            out.push_back(v.var);
            emit(",__ftl_e-__ftl_b);");
        }
        for (usize k=0;k<=plan.prefix;++k) emit("}");
        for (const auto& v:items) if (!v.red.id.empty()) emit(v.red.storage()+".finish(*"+v.outside+");");
        emit("{");
        plan.open_range();
        for (const auto& v:items) if (!v.red.id.empty()) {
            String result="__ftl_omp_result"+v.red.id;
            emit(v.type+" "+result+"="+v.red.storage()+".offset;");
            emit(v.red.storage()+".read("+result+",__ftl_i-__ftl_b"+(inclusive?"+1":"")+");");
            emit("const "+v.type+"&");
            out.push_back(v.var);
            emit("="+result+";");
        }
        emit("{");
        if (inclusive) body(p,after-1); else body(i+1,mark);
        emit("}");
        if (copy_last) {
            emit("if (__ftl_i==__ftl_n-1) {");
            last();
            emit("}");
        }
        i=after;
        plan.close();
        emit("}");
    }
};
