// MIT License, see LICENSE
// One registration per list item. libgomp allocates one chunk per
// worker, keyed by the address of the first selected element. The byte
// after the selected elements records whether that worker initialized it.
static constexpr StringView omp_task_reduction_runtime = R"(
static inline unsigned long __ftl_omp_task_slot(unsigned long* d, unsigned long n,
                                              unsigned long size, unsigned long align) {
    if (!n || !size || !align || d[1]>~0UL-(align-1)) __builtin_trap();
    unsigned long off=(d[1]+align-1)&(0UL-align);
    if (off==~0UL || n>(~0UL-off-1)/size) __builtin_trap();
    d[1]=off+n*size+1;
    if (align>d[2]) d[2]=align;
    return off;
}
static inline void __ftl_omp_task_stride(unsigned long* d, unsigned long threads) {
    if (d[1]>~0UL-(d[2]-1)) __builtin_trap();
    d[1]=(d[1]+d[2]-1)&(0UL-d[2]);
    if (threads && d[1]>~0UL/threads) __builtin_trap();
}
)";

template<class Emit> struct OmpTaskReduction {
    OmpReductions<Emit>& rules;
    Emit& emit;
    Vec<Token>& out;
    explicit OmpTaskReduction(OmpReductions<Emit>& r) : rules(r), emit(r.emit), out(r.out) {}

    String element(const OmpRedItem& r) const {
        return lex_options.cxx ? "__ftl_omp_element"+r.id : r.policy();
    }
    template<class Item> void prepare(Item& v, usize pos, bool& sync) const {
        if (!v.red.section) {
            emit("typedef __typeof__(");
            out.push_back(v.var);
            emit(") "+v.type+"; "+v.type+"* "+v.outside+"=&");
            out.back().suffix |= SufOmpReduction;
            out.push_back(v.var);
            emit(";");
        }
        rules.bind(v,pos,sync);
        if (!v.red.section)
            emit("const unsigned long "+v.red.count()+"=sizeof("+v.type+")/sizeof("+element(v.red)+");");
    }
    String bias(const OmpRedItem& r) const { return r.lo()+"*sizeof("+element(r)+")"; }
    template<class Item> String address(const Item& v) const {
        String p="(unsigned long)"+v.outside;
        return v.red.section ? "("+p+"+"+bias(v.red)+")" : p;
    }
    template<class Item> bool local(const Item& v, bool simd) const {
        return simd && v.op=="+" && !v.red.custom && !v.red.section;
    }
    // GCC can snapshot an implicit shared scalar when it is only read
    // by the task. Restrict this to arithmetic updates of private slots.
    // Calls, address-taking, indirect writes and scheduling points all
    // require retaining the ordinary task data environment.
    template<class Items> void readonly_inputs(const Items& items, usize first, usize stop) const {
        if (any_of(items,[](const auto& v) { return v.red.custom || v.op.empty(); })) return;
        Vec<Token> inputs;
        bool rhs=false;
        unsigned depth=0;
        for (usize j=first; j<stop; ++j) {
            const Token& t=rules.in[j];
            switch (t.kind) {
            case Tok::LBrace: case Tok::RBrace: case Tok::Semi: rhs=false; break;
            case Tok::LBrack: ++depth; break;
            case Tok::RBrack: if (!depth) return; --depth; break;
            case Tok::Assign: case Tok::PlusEq: case Tok::MinusEq: case Tok::StarEq:
            case Tok::SlashEq: case Tok::PipeEq: case Tok::AmpEq: case Tok::CaretEq:
                if (depth || rhs) return;
                rhs=true;
                break;
            case Tok::Ident:
                if (any_of(items,[&](const auto& v) { return v.var.sym==t.sym; })) break;
                if (!depth && !rhs) return;
                if (none_of(inputs,[&](const Token& id) { return id.sym==t.sym; })) inputs.push_back(t);
                break;
            case Tok::IntLit: case Tok::FloatLit: case Tok::Plus: case Tok::Minus:
            case Tok::Slash: case Tok::Percent: case Tok::Pipe: case Tok::Caret: break;
            default: return;
            }
        }
        if (inputs.empty()) return;
        emit(",__ftl_omp_task_reads_marker(");
        for (const auto& t:inputs) out.push_back(t);
        emit(")");
    }
    template<class Items,class Match>
    void descriptor(const Items& items, usize n, const String& d, Match match, bool parallel=false) const {
        emit("unsigned long "+d+"["+std::to_string(7+n*3)+"]={"+std::to_string(n)+",0,64,~0UL};");
        usize k=7;
        for (const auto& v:items) if (match(v)) {
            String elem=element(v.red);
            String align=String(lex_options.cxx ? "alignof(" : "_Alignof(")+elem+")";
            if (!v.red.alignment.empty())
                align="("+v.red.alignment+">"+align+" ? "+v.red.alignment+" : "+align+")";
            emit(d+"["+std::to_string(k)+"]="+address(v)+";"
                 +d+"["+std::to_string(k+1)+"]=__ftl_omp_task_slot("+d+","+v.red.count()+",sizeof("+elem+"),"+align+");");
            k+=3;
        }
        // The runtime multiplies the stride by the actual team size.
        // Before GOMP_parallel_reductions this can be any positive int.
        emit("__ftl_omp_task_stride("+d+","+(parallel ? "2147483647UL" : "omp_get_num_threads()")+");");
    }

    template<class Item> void operate(const Item& v, bool init, const String& priv, const String& orig) const {
        const auto& r=v.red;
        String elem=element(r);
        String a="(("+elem+"*)("+priv+")+__ftl_j)", b="(("+elem+"*)("+orig+")+__ftl_j)";
        if (!init) std::swap(a,b);
        emit("for (unsigned long __ftl_j=0;__ftl_j<"+r.count()+";++__ftl_j)");
        if (!lex_options.cxx) rules.c_operation(v,init,a,b);
        else if (init) emit("__ftl_omp_red_construct<"+r.policy()+">(*"+a+",*"+b+");");
        else {
            emit(r.policy()+"::__ftl_join(*"+a+",*"+b+");");
            emit("for (unsigned long __ftl_j="+r.count()+";__ftl_j;--__ftl_j)"
                 "__ftl_omp_red_destroy((("+elem+"*)("+priv+"))[__ftl_j-1]);");
        }
    }
    template<class Item> String flag(const Item& v, const String& ptr) const {
        return "((unsigned char*)("+ptr+"))["+v.red.count()+"*sizeof("+element(v.red)+")]";
    }
    template<class Item> void bind(const Item& v, const String& ptr, const String& orig) const {
        // A child may already have initialized this slot, including when
        // the enclosing worksharing construct is entered by several tasks.
        String used=flag(v,ptr);
        emit("if (!"+used+") {");
        operate(v,true,ptr,orig);
        emit(used+"=1; }");
        if (v.red.section) {
            // Register only the contiguous section. Like GCC, reverse the
            // byte displacement in integer address space for subscripting.
            omp_c_marker(out,v.var.loc(),"__ftl.omp.use.section");
            out.push_back(v.var);
            emit("=(unsigned long)("+ptr+")-"+bias(v.red)+";");
        } else {
            omp_c_marker(out,v.var.loc(),"__ftl.omp.use.addr");
            out.push_back(v.var);
            emit("=(unsigned long)("+ptr+");");
        }
    }
    template<class Items> void remap(const Items& items, usize n, bool simd) const {
        // A nested task can be passed an already-remapped address.
        // Initializers using omp_orig still require the original address.
        bool original=any_of(items,[](const auto& v) { return v.red.custom; });
        emit("void* __ftl_remap["+std::to_string(original ? n*2 : n)+"]={");
        for (const auto& v:items) if (!v.op.empty()) emit("(void*)"+address(v)+",");
        emit("};GOMP_task_reduction_remap("+std::to_string(n)+","+std::to_string(original ? n : 0)+",__ftl_remap);");
        usize k=0;
        for (const auto& v:items) if (!v.op.empty()) {
            if (local(v,simd)) {
                emit(v.type);
                out.push_back(v.var);
                emit("=0;");
            } else bind(v,"__ftl_remap["+std::to_string(k)+"]",
                        original ? "__ftl_remap["+std::to_string(n+k)+"]" : address(v));
            ++k;
        }
    }
    template<class Items,class Match>
    void combine(const Items& items, const String& d, const String& threads, Match match) const {
        emit("for (unsigned __ftl_tid=0; __ftl_tid<"+threads+"; ++__ftl_tid) {"
             "unsigned char* __ftl_base=(unsigned char*)"+d+"[2]+__ftl_tid*"+d+"[1];");
        usize k=7;
        for (const auto& v:items) if (match(v)) {
            String ptr="(__ftl_base+"+d+"["+std::to_string(k+1)+"])";
            emit("if ("+flag(v,ptr)+") {");
            operate(v,false,ptr,d+"["+std::to_string(k)+"]");
            emit("}");
            k+=3;
        }
        emit("}");
    }
};
