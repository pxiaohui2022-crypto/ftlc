// MIT License, see LICENSE
// Included by expand_omp. Encode the evaluated part of a context selector
// in the token stream. Leave the variant name, formal parameter names and
// dynamic tests to ordinary lookup in the parser, also when replaying a BMI.
if ((word("declare") && marker(i+1, variant_id)) ||
    ((word("begin") || word("end")) && marker(i+1, declare_id) && marker(i+2, variant_id))) {
    if (parent.depth) fatal(loc, "OpenMP declare variant in a structured block");
    if (accept("end")) {
        i += 2;
        if (variant_regions.empty()) fatal(loc, "unmatched OpenMP end declare variant");
        variant_regions.pop_back();
        annotation("__ftl.omp.variant.end");
        finish();
        return;
    }
    bool region = accept("begin");
    if (region) variant_regions.push_back(loc);
    i += 2;
    annotation(region ? "__ftl.omp.variant.begin" : "__ftl.omp.variant");
    auto keep_args = [&] {
        if (kind() != Tok::LParen) fatal(loc, "expected OpenMP variant argument list");
        usize e = group_end(i);
        out.insert(out.end(), in.begin()+i, in.begin()+e);
        i = e;
    };
    if (!region) keep_args();
    bool matched = false;
    while (!marker(i,end)) {
        if (!matched && accept("match")) {
            matched = true;
            take(Tok::LParen);
            usize q = group_end(i-1)-1;
            OmpSelector selector{lx,in,i,q,requirements,loc};
            OmpMatch m = selector.parse();
            if (i != q) fatal(loc, "invalid OpenMP variant selector");
            ++i;
            annotation("__ftl.omp.match." + m.constructs);
            emit("(" + std::to_string(m.score) + "ULL," + std::to_string(m.device) +
                 (m.compatible ? ",1)" : ",0)"));
            for (u32 t : m.traits) annotation("__ftl.omp.trait." + String(interner().name(t)));
            for (auto span : {Pair<usize,usize>{m.condition,m.condition_end}, Pair<usize,usize>{m.device_arg,m.device_end}}) {
                emit("(");
                out.insert(out.end(),in.begin()+span.first,in.begin()+span.second);
                emit(")");
            }
        } else if (!region && (word("adjust_args") || word("append_args"))) {
            out.push_back(in[i++]);
            keep_args();
        } else fatal(loc,"invalid OpenMP declare variant clause");
        if (kind() == Tok::Comma && marker(++i,end)) fatal(loc,"missing OpenMP variant clause");
    }
    if (!matched) fatal(loc,"missing OpenMP variant match clause");
    annotation("__ftl.omp.variant.done");
    finish();
    return;
}
if (accept("dispatch")) {
    Vec<Token> device, novariants, nocontext, ptrs;
    OmpDependPlan<decltype(emit)> deps{in,out,i,loc,end,emit};
    bool no_wait = false;
    while (!marker(i,end)) {
        if (novariants.empty() && accept("novariants")) novariants = expression();
        else if (nocontext.empty() && accept("nocontext")) nocontext = expression();
        else if (device.empty() && accept("device")) device = expression();
        else if (!no_wait && accept("nowait")) no_wait = true;
        else if (accept("depend")) deps.parse(true);
        else if (accept("is_device_ptr")) {
            take(Tok::LParen);
            for (;;) {
                Token id = take(Tok::Ident);
                if (any_of(ptrs,[&](const auto& t) { return t.sym == id.sym; }))
                    fatal(id.loc(), "duplicate OpenMP dispatch device pointer");
                ptrs.push_back(id);
                if (kind() != Tok::Comma) break;
                ++i;
            }
            take(Tok::RParen);
        } else fatal(loc, "invalid OpenMP dispatch clause");
        if (kind() == Tok::Comma && marker(++i,end)) fatal(loc, "missing OpenMP dispatch clause");
    }
    finish();
    usize after = statement_end(statement_end,i,0);
    if (after < i+4 || at(after-1) != Tok::Semi || at(after-2) != Tok::RParen || word("return")
        || word("if") || word("while") || word("for"))
        fatal(loc,"expected a call or assignment of a call in OpenMP dispatch");
    emit("{");
    // A depend property still present at dispatch has taskwait semantics.
    // nowait alone has no effect (OpenMP 5.2, section 7.6).
    if (!deps.empty()) {
        deps.prepare();
        emit("GOMP_taskwait_depend(__ftl_deps);");
        deps.finish();
    }
    if (!device.empty()) {
        emit(c ? "int __ftl_old_device=omp_get_default_device(); omp_set_default_device(("
               : "__ftl_omp_dispatch_device __ftl_dispatch_guard((");
        copy(device);
        emit("));");
    }
    auto dispatch = [&](StringView mode) {
        annotation(mode);
        emit("(");
        copy(ptrs);
        emit(")");
        out.insert(out.end(), in.begin()+i, in.begin()+after);
    };
    for (int n : {0,1}) {
        const auto& test = n ? nocontext : novariants;
        if (test.empty()) continue;
        emit("if (");
        copy(test);
        emit(") {");
        dispatch(n ? "__ftl.omp.dispatch.plain" : "__ftl.omp.dispatch.base");
        emit("} else ");
    }
    emit("{");
    dispatch("__ftl.omp.dispatch.select");
    emit("}");
    if (c && !device.empty()) emit("omp_set_default_device(__ftl_old_device);");
    emit("}");
    i = after;
    return;
}
