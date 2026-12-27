// MIT License, see LICENSE
// Included in OmpLoopPlan. A sequence index counts loops, not braces.
// Preserve each component's induction type, step and independent lifetime.
template<class StatementEnd, class Body>
void fuse(const StatementEnd& statement_end, Body body) {
    usize first = 0, count = 0;
    auto done = [&] { return kind() == Tok::Ident && in[i].sym == end; };
    while (!done()) {
        if (!count && word("looprange")) {
            ++i;
            take(Tok::LParen);
            first = literal_count(read(Tok::Comma))-1;
            count = literal_count(read(Tok::RParen));
        } else if (transforms.empty() && word("apply")) {
            ++i;
            take(Tok::LParen);
            if (word("fused")) {
                ++i;
                if (kind() == Tok::LParen) {
                    ++i;
                    if (literal_count(read(Tok::RParen)) != 1)
                        fatal(loc, "OpenMP fuse generates only one fused loop");
                }
                take(Tok::Colon);
            }
            if (!word("unroll") && !word("tile")) fatal(loc, "unsupported OpenMP fuse transformation");
            transforms.push_back(parse_transform(true));
            if (transforms.front().sizes.size() != 1) fatal(loc, "OpenMP fuse generates only one fused loop");
            take(Tok::RParen);
        } else fatal(loc, "unexpected OpenMP fuse clause");
        if (kind() == Tok::Comma && (++i, done())) fatal(loc, "missing OpenMP fuse clause");
    }
    ++i;
    take(Tok::LBrace);
    struct Loop {
        Dimension d;
        usize header, start;
    };
    Vec<Loop> loops;
    usize depth = 1;
    while (depth) {
        if (kind() == Tok::LBrace) { ++depth; ++i; continue; }
        if (kind() == Tok::RBrace) { --depth; ++i; continue; }
        // The same lexical index can be reused in successive loops. Only
        // the bounds of one nest, never a sibling, are in scope here.
        usize header = i;
        OmpLoopPlan<Emit> axis{in,out,i,loc,begin,end,emit};
        axis.parse_dimension(loops.size());
        loops.push_back({std::move(axis.dims.front()), header, i});
        i = statement_end(statement_end,i,0);
    }
    usize finish = i;
    if (!count) count = loops.size();
    if (!count || first >= loops.size() || count > loops.size()-first)
        fatal(loc, "OpenMP looprange exceeds the loop sequence");
    usize last = first+count;
    auto original = [&](const Loop& loop) {
        out.insert(out.end(), in.begin()+loop.header, in.begin()+loop.start);
        i = loop.start;
        body();
    };
    emit("{");
    for (usize k = 0; k < first; ++k) original(loops[k]);
    emit("__ftl_omp_u64 __ftl_fused_n = 0;");
    for (usize k = first; k < last; ++k) {
        const auto& d = loops[k].d;
        emit_dimension(d);
        if (!transforms.empty() && transforms.front().full) check_fixed_bounds(d,d.count);
        emit("if (" + d.count + " > __ftl_fused_n) __ftl_fused_n = " + d.count + ";");
    }
    // The generated canonical loop can itself be tiled or unrolled. Use
    // the regular point-loop machinery so tails and static locals agree.
    serial = true;
    Dimension fused{};
    fused.type = "__ftl_omp_u64";
    fused.lo = "0ULL";
    fused.count = "__ftl_fused_n";
    fused.var = loops[first].d.var;
    fused.var.sym = interner().intern("__ftl_fused_pos");
    fused.var.spelling = 0;
    dims.push_back(std::move(fused));
    transform_bounds();
    emit("const __ftl_omp_u64 __ftl_n = " + transform_count(0,0) + ";");
    open();
    for (usize k = first; k < last; ++k) {
        const auto& d = loops[k].d;
        emit("if (__ftl_fused_pos < " + d.count + ") {");
        if (!d.decl.empty()) emit(d.type);
        out.push_back(d.var);
        emit(" = " + value(d,"__ftl_fused_pos") + ";");
        bind_range(d);
        // A continue ends this component, not the whole fused iteration.
        emit("do {");
        i = loops[k].start;
        body();
        emit("} while (0); }");
    }
    close();
    // Restore externally declared indices, including zero-trip loops.
    // Source order matters when two loops use the same variable.
    for (usize k = first; k < last; ++k) {
        const auto& d = loops[k].d;
        if (!d.decl.empty()) continue;
        out.push_back(d.var);
        emit(" = " + value(d,d.count) + ";");
    }
    for (usize k = last; k < loops.size(); ++k) original(loops[k]);
    emit("}");
    i = finish;
}
