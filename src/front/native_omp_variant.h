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
        } else if (!region && word("append_args")) {
            out.push_back(in[i++]);
            take(Tok::LParen);
            emit("(");
            OmpInteropPlan<decltype(emit)> plan{lx,in,out,i,loc,end,emit};
            for (;;) {
                if (!accept("interop")) fatal(loc,"expected an OpenMP append_args interop operation");
                take(Tok::LParen);
                auto t=plan.modifiers();
                take(Tok::RParen);
                emit("("+std::to_string(t.mask));
                for (const auto& id:t.preferences) {
                    emit(",");
                    if (id[0].kind==Tok::StrLit) emit(std::to_string(plan.runtime_id(id)));
                    else copy(id);
                }
                emit(")");
                if (kind()!=Tok::Comma) break;
                ++i;
            }
            take(Tok::RParen);
            emit(")");
        } else if (!region && word("adjust_args")) {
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
    Vec<Token> device, novariants, nocontext, ptrs, addresses, interop;
    OmpDependPlan<decltype(emit)> deps{in,out,i,loc,end,emit};
    OmpTargetPlan<decltype(emit)> ranges{in,out,i,loc,end,emit};
    bool no_wait = false;
    while (!marker(i,end)) {
        if (novariants.empty() && accept("novariants")) novariants = expression();
        else if (nocontext.empty() && accept("nocontext")) nocontext = expression();
        else if (device.empty() && accept("device")) device = expression();
        else if (!no_wait && accept("nowait")) no_wait = true;
        else if (accept("depend")) deps.parse(true);
        else if (accept("has_device_addr")) {
            take(Tok::LParen);
            usize first=ranges.maps.size();
            ranges.items(0,ranges.maps);
            for (usize j=first;j<ranges.maps.size();++j) {
                auto& m=ranges.maps[j];
                if (m.dims.empty() && m.object.size()==1 && m.object[0].kind==Tok::Ident) {
                    Token id=m.object[0];
                    auto same=[&](const auto& t) { return t.sym==id.sym; };
                    if (any_of(ptrs,same) || any_of(addresses,same))
                        fatal(id.loc(),"duplicate OpenMP dispatch device item");
                    addresses.push_back(id);
                }
            }
        } else if (word("is_device_ptr") || word("interop")) {
            bool handle=word("interop");
            auto& list=handle ? interop : ptrs;
            ++i;
            if (handle && !list.empty()) fatal(loc,"duplicate OpenMP dispatch interop clause");
            take(Tok::LParen);
            for (;;) {
                Token id = take(Tok::Ident);
                auto same=[&](const auto& t) { return t.sym==id.sym; };
                if (!handle && (any_of(ptrs,same) || any_of(addresses,same)))
                    fatal(id.loc(), "duplicate OpenMP dispatch device item");
                list.push_back(id);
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
    // Freeze address and extent once in the encountering context. This
    // also covers members and elements of a larger listed array.
    if (!ranges.maps.empty()) {
        String n=std::to_string(ranges.maps.size());
        emit("void* __ftl_map["+n+"]; unsigned long __ftl_sizes["+n+"];");
        for (usize j=0;j<ranges.maps.size();++j)
            ranges.mapping(ranges.maps[j],std::to_string(j),false,true);
    }
    // Follow GNU's initial-device lowering. A remaining dependency is
    // a taskwait, optionally deferred. Interop arguments are initialized
    // before the call and destroyed when it returns.
    if (!deps.empty()) {
        deps.prepare();
        emit(no_wait ? "GOMP_taskwait_depend_nowait(__ftl_deps);" : "GOMP_taskwait_depend(__ftl_deps);");
        deps.finish();
    }
    bool set_device=!device.empty() || !interop.empty();
    if (set_device) {
        emit("int __ftl_dispatch_num=");
        if (device.empty()) {
            if (interop.size()!=1) fatal(loc,"multiple OpenMP dispatch interop handles require a device clause");
            emit("(int)omp_get_interop_int(");
            out.push_back(interop.front());
            emit(",omp_ipr_device_num,0);");
        } else {
            emit("(");
            copy(device);
            emit(");");
        }
        emit(c ? "int __ftl_old_device=omp_get_default_device(); omp_set_default_device(__ftl_dispatch_num);"
               : "__ftl_omp_dispatch_device __ftl_dispatch_guard(__ftl_dispatch_num);");
    }
    auto dispatch = [&](StringView mode) {
        annotation(mode);
        emit("(");
        copy(ptrs);
        emit(")(");
        copy(addresses);
        emit(")(");
        if (!ranges.maps.empty()) emit("__ftl_map __ftl_sizes");
        emit(")(");
        copy(interop);
        emit(")(");
        if (set_device) emit("__ftl_dispatch_num");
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
    if (c && set_device) emit("omp_set_default_device(__ftl_old_device);");
    emit("}");
    i = after;
    return;
}
