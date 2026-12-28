// MIT License, see LICENSE
// Init and destroy transfer the address of an omp_interop_t. Use transfers
// its value. Keep the three ordered lists separate, as required by libgomp.
struct OmpInteropType {
    unsigned mask = 0;
    Vec<Vec<Token>> preferences;
};

template<class Emit> struct OmpInteropPlan {
    const LexResult& lx;
    const Vec<Token>& in;
    Vec<Token>& out;
    usize& i;
    SrcLoc loc;
    u32 end;
    Emit& emit;
    OmpDependPlan<Emit> deps{in,out,i,loc,end,emit};
    bool c = !lex_options.cxx;

    bool accept(StringView s) {
        if (!deps.word(s)) return false;
        ++i;
        return true;
    }
    void need(Tok k) {
        if (!deps.accept(k)) fatal(loc,"invalid OpenMP interop syntax");
    }
    OmpInteropType modifiers() {
        OmpInteropType t;
        do {
            if (accept("prefer_type")) {
                if (!t.preferences.empty()) fatal(loc,"duplicate OpenMP interop prefer_type");
                need(Tok::LParen);
                do {
                    if (deps.at(i)==Tok::LBrace) fatal(loc,"unsupported OpenMP interop preference set");
                    t.preferences.push_back(deps.argument());
                } while (deps.accept(Tok::Comma));
                need(Tok::RParen);
            } else {
                unsigned bit=accept("target") ? 1 : accept("targetsync") ? 2 : 0;
                if (!bit || (t.mask&bit)) fatal(loc,"expected distinct OpenMP interop types");
                t.mask|=bit;
            }
        } while (deps.accept(Tok::Comma));
        if (!t.mask) fatal(loc,"OpenMP interop init requires target or targetsync");
        return t;
    }
    // Shared by interop init and declare variant append_args.
    unsigned runtime_id(const Vec<Token>& id) const {
        String runtime;
        for (const auto& tok : id) {
            if (tok.kind!=Tok::StrLit) fatal(loc,"expected OpenMP interop runtime string");
            runtime+=lx.strings[tok.str];
        }
        unsigned next=1;
        for (StringView key:{"cuda","cuda_driver","opencl","sycl","hip","level_zero","hsa"}) {
            if (runtime==key) return next;
            ++next;
        }
        warning(Warn::Cpp,loc,"unknown OpenMP foreign runtime '{}'",runtime);
        return 129;
    }
    // GOMP_5.1.3 encodes each runtime as 0x80, ID, 0x80, attributes,
    // NUL. End the list with another NUL. Unknown runtimes use ID 0x81.
    void preference(const OmpInteropType& t, String name) {
        Vec<String> ids;
        for (auto& id : t.preferences) {
            if (id[0].kind==Tok::StrLit) {
                ids.push_back(std::to_string(runtime_id(id)));
            } else {
                String key=name+"_"+std::to_string(ids.size());
                emit("enum {"+key+"=(");
                deps.append(id);
                emit(")};");
                ids.push_back("("+key+">=1 && "+key+"<=7 ? "+key+" : 129)");
            }
        }
        emit("static const char "+name+"[]={");
        for (const auto& code : ids) emit("(char)128,(char)"+code+",(char)128,0,");
        emit("0};");
    }
    void handles(const Vec<Token>& list, String name, bool value=false) {
        if (list.empty()) return;
        emit("void* "+name+"["+std::to_string(list.size())+"];");
        for (usize k=0;k<list.size();++k) {
            const Token& id=list[k];
            emit(c ? "_Static_assert(" : "static_assert(");
            for (StringView cv:{"","volatile ","const ","const volatile "}) {
                if (!value && cv.starts_with("const")) break;
                if (!cv.empty()) emit(" || ");
                emit(c ? "__builtin_types_compatible_p(__typeof__(&" : "std::is_same_v<decltype(&");
                out.push_back(id);
                emit("),");
                emit(cv);
                emit(c ? "omp_interop_t*)" : "omp_interop_t*>");
            }
            emit(",\"expected OpenMP interop handle of type omp_interop_t\");");
            emit(name+"["+std::to_string(k)+"]=(void*)"+(value ? "" : "&"));
            out.push_back(id);
            emit(";");
        }
    }
    void lower() {
        Vec<Token> device,init,use,destroy;
        Vec<OmpInteropType> types;
        Vec<usize> index;
        UnorderedSet<u32> seen;
        bool nowait=false, prefer=false;
        auto done=[&] { return deps.at(i)==Tok::Ident && in[i].sym==end; };
        while (!done()) {
            if (accept("depend")) deps.parse();
            else if (!nowait && accept("nowait")) nowait=true;
            else if (device.empty() && accept("device")) {
                need(Tok::LParen);
                if (deps.at(i+1)==Tok::Colon && accept("device_num")) ++i;
                device=deps.argument();
                need(Tok::RParen);
            } else {
                Vec<Token>* list=accept("init") ? &init : accept("use") ? &use :
                                 accept("destroy") ? &destroy : nullptr;
                if (!list) fatal(loc,"invalid OpenMP interop clause");
                need(Tok::LParen);
                if (list==&init) {
                    types.push_back(modifiers());
                    prefer|=!types.back().preferences.empty();
                    need(Tok::Colon);
                }
                do {
                    if (done() || deps.at(i)!=Tok::Ident) fatal(loc,"expected OpenMP interop variable");
                    if (!seen.insert(in[i].sym).second) fatal(loc,"duplicate OpenMP interop variable");
                    if (list==&init) index.push_back(types.size()-1);
                    list->push_back(in[i++]);
                } while (deps.accept(Tok::Comma));
                need(Tok::RParen);
            }
            if (deps.accept(Tok::Comma) && done()) fatal(loc,"missing OpenMP interop clause");
        }
        if (seen.empty()) fatal(loc,"OpenMP interop requires an action clause");
        for (const auto& t : types)
            if (!deps.empty() && !(t.mask&2)) fatal(loc,"OpenMP interop depend requires targetsync");
        emit("{");
        emit(c ? "_Static_assert(" : "static_assert(");
        emit("sizeof(omp_interop_t)==sizeof(void*),\"invalid OpenMP interop handle size\");");
        if (!device.empty()) {
            emit(c ? "__auto_type __ftl_idev=(" : "auto __ftl_idev=(");
            deps.append(device);
            emit(");");
            if (c) emit(omp_c_integral("__ftl_idev"));
            else emit("static_assert(std::is_integral_v<decltype(__ftl_idev)> || std::is_enum_v<decltype(__ftl_idev)>,"
                      "\"expected integral OpenMP interop device\");");
        }
        handles(init,"__ftl_init");
        handles(use,"__ftl_use",true);
        handles(destroy,"__ftl_destroy");
        if (!init.empty()) {
            emit("int __ftl_mask[]={");
            for (usize k : index) emit(std::to_string(types[k].mask)+",");
            emit("};");
        }
        if (prefer) {
            for (usize k=0;k<types.size();++k)
                if (!types[k].preferences.empty()) preference(types[k],"__ftl_pref"+std::to_string(k));
            emit("const char* __ftl_prefs[]={");
            for (usize k : index) emit(types[k].preferences.empty() ? "0," : "__ftl_pref"+std::to_string(k)+",");
            emit("};");
        }
        deps.prepare();
        emit("GOMP_interop(");
        emit(device.empty() ? "-5," : "(int)__ftl_idev,");
        emit(std::to_string(init.size())+(init.empty() ? ",0,0," : ",__ftl_init,__ftl_mask,"));
        emit(prefer ? "__ftl_prefs," : "0,");
        emit(std::to_string(use.size())+(use.empty() ? ",0," : ",__ftl_use,"));
        emit(std::to_string(destroy.size())+(destroy.empty() ? ",0," : ",__ftl_destroy,"));
        emit(nowait ? "1," : "0,");
        emit(deps.empty() ? "0);" : "__ftl_deps);");
        deps.finish();
        emit("}");
    }
};
