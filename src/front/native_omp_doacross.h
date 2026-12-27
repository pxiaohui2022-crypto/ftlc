// MIT License, see LICENSE
// OpenMP ordered cross-iteration dependencies use libgomp's doacross ABI.
// Its first dimension is the worksharing ordinal (including collapse).
// Remaining dimensions are local to that ordinal, not scheduled separately.
template<class Emit> static void omp_doacross_runtime(Emit& emit, bool c) {
    auto function = [&](String name) {
        if (!c) emit("extern \"C\" " + name + " noexcept;");
        else emit("extern " + name + " __attribute__((__nothrow__));");
    };
    function("void GOMP_doacross_ull_post(__ftl_omp_u64*)");
    function("void GOMP_doacross_ull_wait(__ftl_omp_u64,...)");
    function(String(c ? "_Bool" : "bool")+" GOMP_loop_ull_doacross_start(unsigned,__ftl_omp_u64*,"
             "long,__ftl_omp_u64,__ftl_omp_u64*,__ftl_omp_u64*,unsigned long*,void**)");
    for (String name : {String("static"), String("dynamic"), String("guided"), String("runtime")})
        function(String(c ? "_Bool" : "bool") + " GOMP_loop_ull_doacross_" + name
                 + "_start(unsigned,__ftl_omp_u64*," + (name == "runtime" ? "" : "__ftl_omp_u64,")
                 + "__ftl_omp_u64*,__ftl_omp_u64*)");
}

static bool omp_across_at(const Vec<Token>& in, usize at, u32 begin) {
    return at + 2 < in.size() && in[at].kind == Tok::Ident && in[at].sym == begin
        && in[at+1].kind == Tok::Ident && in[at+1].sym == interner().intern("ordered")
        && in[at+2].kind == Tok::Ident
        && (in[at+2].sym == interner().intern("doacross") || in[at+2].sym == interner().intern("depend"));
}

template<class Emit> struct OmpDoacross {
    OmpLoopPlan<Emit>& p;
    Emit& emit;

    template<class End> void prepare(End& skip) {
        usize stop = skip(skip, p.i, 0);
        bool any = false;
        usize rank = p.collapsed();
        // A plain ordered clause can bind either a block or a stand-alone
        // directive. Select its ABI before emitting the loop start.
        for (usize k = p.i; k < stop; ++k) {
            if (p.in[k].kind != Tok::Ident || p.in[k].sym != p.begin) continue;
            if (k+1 < stop && p.in[k+1].kind == Tok::Ident && p.in[k+1].sym == interner().intern("parallel")) {
                k = skip(skip, k, 0) - 1;
                continue;
            }
            if (!omp_across_at(p.in, k, p.begin)) continue;
            any = true;
            if (k+6 >= stop || p.in[k+4].kind != Tok::Ident || interner().name(p.in[k+4].sym) != "sink"
                || p.in[k+6].kind != Tok::Ident || interner().name(p.in[k+6].sym) == "omp_cur_iteration") continue;
            rank = 1;
            for (usize j = k+6; j < stop && p.in[j].kind != Tok::RParen; ++j)
                if (p.in[j].kind == Tok::Comma) ++rank;
            break;
        }
        usize depth = p.collapsed();
        if (!p.ordered_arg.empty()) {
            if (p.ordered_arg.size() == 1 && p.ordered_arg[0].kind == Tok::IntLit) {
                if (p.ordered_arg[0].ival <= 0) fatal(p.loc, "expected a positive OpenMP ordered depth");
                depth = usize(p.ordered_arg[0].ival);
            } else {
                // Named constants are resolved later by the language
                // front end. A sink vector fixes the required depth.
                depth = rank;
                emit(lex_options.cxx ? "static_assert(((" : "_Static_assert(((");
                p.copy(p.ordered_arg);
                emit(")|0) == " + std::to_string(depth) + ", \"invalid OpenMP ordered depth\");");
            }
            if (depth < p.collapsed()) fatal(p.loc, "OpenMP ordered depth is less than collapse");
        }
        if (any || depth > p.collapsed()) p.doacross = depth;
    }
    String schedule() const { return p.schedule == "auto" ? String("static") : p.schedule; }
    usize rank() const { return p.doacross - p.collapsed() + 1; }
    static String coord(usize k) { return "__ftl_coord" + std::to_string(k); }
    static String dest(usize k) { return "__ftl_dest" + std::to_string(k); }
    void open() {
        open(false,[] {});
    }
    template<class Bind> void open(bool task,Bind bind) {
        // No workshare is needed for an empty nest. In particular, a
        // zero trailing extent is not a valid radix for a wait address.
        emit("if (__ftl_n");
        for (usize k = p.collapsed(); k < p.doacross; ++k) emit("&& " + p.dims[k].count);
        emit(") { __ftl_omp_u64 __ftl_counts[] = { __ftl_n");
        for (usize k = p.collapsed(); k < p.doacross; ++k) emit("," + p.dims[k].count);
        String chunk = !p.chunk.empty() ? "__ftl_chunk" : schedule() == "static" ? "0" : "1";
        emit("}; __ftl_omp_u64 __ftl_b, __ftl_e;");
        if (task) {
            unsigned sched=schedule()=="runtime" ? 0 : schedule()=="static" ? 1 : schedule()=="dynamic" ? 2 : 3;
            emit("int __ftl_has_chunk=GOMP_loop_ull_doacross_start("+std::to_string(rank())+",__ftl_counts,"
                 +std::to_string(sched | (1u<<31))+"L,"+(sched ? chunk : "0")+","
                 "&__ftl_b,&__ftl_e,__ftl_work_group,0);");
            bind();
            emit("if (__ftl_has_chunk) do {");
        } else emit("if (GOMP_loop_ull_doacross_" + schedule() + "_start("
             + std::to_string(rank()) + ", __ftl_counts," + (schedule() == "runtime" ? String() : chunk + ",")
             + "&__ftl_b,&__ftl_e)) do {");
        emit("for (__ftl_omp_u64 __ftl_i=__ftl_b; __ftl_i<__ftl_e; ++__ftl_i) {"
               "__ftl_omp_u64 __ftl_pos=__ftl_i;");
        for (usize k = p.collapsed(); k--;) {
            const auto& d = p.dims[k];
            emit("const __ftl_omp_u64 " + coord(k) + " = __ftl_pos" + (k ? " % " + d.count : String()) + ";");
            if (k) emit("__ftl_pos /= " + d.count + ";");
        }
        for (usize k = 0; k < p.doacross; ++k) {
            const auto& d = p.dims[k];
            if (k >= p.collapsed())
                emit("for (__ftl_omp_u64 " + coord(k) + "=0;" + coord(k) + "<" + d.count + ";++" + coord(k) + ") {");
            emit(d.type);
            p.out.push_back(d.var);
            emit("=" + p.value(d, coord(k)) + ";");
        }
    }
    void last() {
        for (usize k = p.collapsed(); k < p.doacross; ++k) emit("&& " + coord(k) + " == " + p.dims[k].count + "-1");
    }
    void close(bool task=false) {
        for (usize k = 0; k < p.braces; ++k) p.take(Tok::RBrace);
        for (usize k = 0; k < rank(); ++k) emit("}");
        emit("} while (GOMP_loop_ull_" + schedule() + "_next(&__ftl_b,&__ftl_e)); GOMP_loop_end_nowait(); }");
        // An empty nest still needs the registration paired with the
        // unconditional workshare reduction finalization.
        if (task) emit("else { GOMP_loop_start(0,1,1,2147483649L,0,0,0,__ftl_work_group,0);"
                       "GOMP_loop_end_nowait(); }");
    }
    void current() {
        emit("__ftl_omp_u64 __ftl_here[] = {__ftl_i");
        for (usize k = p.collapsed(); k < p.doacross; ++k) emit("," + coord(k));
        emit("};");
    }
    void previous() {
        // omp_cur_iteration - 1 is the preceding logical iteration,
        // including carry across the end of each inner loop.
        current();
        emit("unsigned __ftl_k=" + std::to_string(rank()) + ";"
             "while (__ftl_k && !__ftl_here[__ftl_k-1]) { --__ftl_k; __ftl_here[__ftl_k]=__ftl_counts[__ftl_k]-1; }"
             "if (__ftl_k) { --__ftl_here[__ftl_k-1]; GOMP_doacross_ull_wait(__ftl_here[0]");
        for (usize k = 1; k < rank(); ++k) emit(",__ftl_here[" + std::to_string(k) + "]");
        emit("); }");
    }
    void sink(SrcLoc loc) {
        emit("int __ftl_valid = 1;");
        for (usize k = 0; k < p.doacross; ++k) {
            if (k) p.take(Tok::Comma);
            const auto& d = p.dims[k];
            if (p.kind() != Tok::Ident || !p.is_var(p.in[p.i], d.var))
                fatal(loc, "OpenMP sink vector must name loop indices in order");
            ++p.i;
            if (p.kind() != Tok::Plus && p.kind() != Tok::Minus) {
                emit("const __ftl_omp_u64 " + dest(k) + "=" + coord(k) + ";");
                continue;
            }
            bool minus = p.kind() == Tok::Minus;
            ++p.i;
            if (p.kind() != Tok::IntLit) fatal(loc, "expected integer offset in OpenMP sink vector");
            String distance = std::to_string(u64(p.in[p.i++].ival)) + "ULL";
            String step = d.stride.empty() || d.unequal ? String("1ULL") : d.step;
            String forward = d.unequal && !d.stride.empty() ? (minus ? d.step : "!" + d.step)
                : String(minus == d.down ? "1" : "0");
            String delta = "__ftl_delta" + std::to_string(k);
            // Locations not on the stride lattice, or outside either
            // boundary, do not denote dependencies. Check before adding.
            emit("const __ftl_omp_u64 " + delta + "=" + distance + "/" + step + ";"
                 "__ftl_valid &= (" + distance + "%" + step + "==0) && ("
                 + forward + " ? " + delta + "<" + d.count + "-" + coord(k) + " : " + delta + "<=" + coord(k) + ");"
                 "const __ftl_omp_u64 " + dest(k) + " = " + coord(k) + " + (" + forward + " ? " + delta + " : 0ULL-" + delta + ");");
        }
        emit("if (__ftl_valid) { __ftl_omp_u64 __ftl_first=" + dest(0) + ";");
        for (usize k = 1; k < p.collapsed(); ++k)
            emit("__ftl_first=__ftl_first*" + p.dims[k].count + "+" + dest(k) + ";");
        emit("GOMP_doacross_ull_wait(__ftl_first");
        for (usize k = p.collapsed(); k < p.doacross; ++k) emit("," + dest(k));
        emit("); }");
    }
    void directive(SrcLoc loc) {
        bool source = false, wait = false;
        emit("{");
        for (;;) {
            bool modern = p.word("doacross");
            if (!modern && !p.word("depend")) fatal(loc, "expected OpenMP doacross clause");
            ++p.i;
            p.take(Tok::LParen);
            emit("{");
            if (p.word("source")) {
                if (source || wait) fatal(loc, "incompatible OpenMP doacross source clause");
                source = true;
                ++p.i;
                if (modern) {
                    p.take(Tok::Colon);
                    if (p.word("omp_cur_iteration")) ++p.i;
                }
                current();
                emit("GOMP_doacross_ull_post(__ftl_here);");
            } else {
                if (!p.word("sink") || source) fatal(loc, "expected OpenMP doacross sink clause");
                wait = true;
                ++p.i;
                p.take(Tok::Colon);
                if (modern && p.word("omp_cur_iteration")) {
                    ++p.i;
                    p.take(Tok::Minus);
                    if (p.kind() != Tok::IntLit || p.in[p.i++].ival != 1)
                        fatal(loc, "expected omp_cur_iteration - 1 in OpenMP sink vector");
                    previous();
                } else sink(loc);
            }
            p.take(Tok::RParen);
            emit("}");
            if (p.kind() == Tok::Ident && p.in[p.i].sym == p.end) { ++p.i; break; }
            if (p.kind() == Tok::Comma) ++p.i;
        }
        emit("}");
    }
};
