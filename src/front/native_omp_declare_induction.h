// MIT License, see LICENSE
// A declaration has two independent types: the induction item and its step.
// Keep lexical visibility and resolve the pair using language type rules.
struct OmpInductionDecl {
    u32 id;
    usize end;
    String name;
    Vec<Token> inductor, collector;
    String c_match(const String& type, const String& step) const {
        return "(__builtin_types_compatible_p(" + type + "," + name
            + "_t) && __builtin_types_compatible_p(__typeof__(" + step + ")," + name + "_s))";
    }
};

template<class Parser>
static void omp_declare_induction(Parser& r, Vec<OmpInductionDecl>& decls, usize& i, SrcLoc loc) {
    bool local = r.scope(i) == Parser::Block;
    auto require = [&](Tok t) { r.require(i,t,loc); };
    require(Tok::LParen);
    if (r.at(i) != Tok::Ident || r.done(i)) fatal(loc, "expected a named OpenMP induction identifier");
    u32 id = r.in[i++].sym;
    require(Tok::Colon);
    Vec<Pair<Vec<Token>,Vec<Token>>> types;
    for (;;) {
        bool pair = r.at(i) == Tok::LParen;
        if (pair) ++i;
        auto t = r.read(i,Tok::RParen,loc,true);
        auto s = t;
        if (pair) {
            require(Tok::Comma);
            s = r.read(i,Tok::RParen,loc,true);
            require(Tok::RParen);
        }
        types.emplace_back(std::move(t),std::move(s));
        if (r.at(i) != Tok::Comma) break;
        ++i;
    }
    require(Tok::RParen);
    Vec<Token> inductor, collector;
    while (!r.done(i)) {
        bool update = r.word(i,"inductor");
        auto& expr = update ? inductor : collector;
        if ((!update && !r.word(i,"collector")) || !expr.empty())
            fatal(loc, "unexpected OpenMP declare induction clause");
        ++i;
        require(Tok::LParen);
        expr = r.read(i,Tok::RParen,loc);
        require(Tok::RParen);
        bool variable = false;
        for (auto& t : expr) if (t.kind == Tok::Ident) {
            StringView name = interner().name(t.sym);
            if (name == "omp_var") variable = true;
            if (name == (update ? "omp_idx" : "omp_var")) fatal(loc, "invalid special variable in OpenMP induction");
            if (name != "omp_var" && name != "omp_step" && name != "omp_idx") t.suffix |= SufOmpInduction;
        }
        if (update && !variable) fatal(loc, "OpenMP inductor must update omp_var");
        if (r.at(i) == Tok::Comma && r.done(++i)) fatal(loc, "missing OpenMP induction clause");
    }
    if (inductor.empty() || collector.empty()) fatal(loc, "OpenMP induction requires inductor and collector clauses");
    ++i;
    usize stop = i;
    for (int depth = 0; stop < r.in.size(); ++stop) {
        if (r.at(stop) == Tok::LBrace) ++depth;
        if (r.at(stop) == Tok::RBrace && --depth < 0) break;
    }
    for (const auto& [t,s] : types) {
        String name = "__ftl_induction_" + std::to_string(decls.size());
        if (lex_options.cxx) {
            r.emit("struct " + name + " { using T = ");
            r.copy(t);
            r.emit("; using S = ");
            r.copy(s);
            r.emit("; static_assert(std::is_object_v<T> && std::is_object_v<S> && !std::is_array_v<T> && "
                   "!std::is_array_v<S> && std::is_same_v<std::remove_cv_t<T>,T> && std::is_same_v<std::remove_cv_t<S>,S>,"
                   "\"invalid OpenMP induction type\");");
            for (const auto& d : decls) if (d.id == id && d.end == stop)
                r.emit("static_assert(!(std::is_same_v<T," + d.name + "::T> && std::is_same_v<S,"
                       + d.name + "::S>),\"duplicate OpenMP induction type\");");
            r.emit("static void advance(T& omp_var,S omp_step) { (void)omp_step;");
            r.copy(inductor);
            r.emit("; } static T value(T initial,S omp_step,__ftl_omp_u64 omp_idx) { (void)omp_step;"
                   "if (omp_idx) { S combined = (");
            r.copy(collector);
            r.emit("); advance(initial,combined); } return initial; } };");
        } else {
            for (const auto& x : {&t,&s}) {
                if (x->front().kind == Tok::KwConst || x->front().kind == Tok::KwVolatile)
                    fatal(loc, "qualified C OpenMP induction type");
                r.emit("typedef ");
                r.copy(*x);
                r.emit(name + (x == &t ? "_t;" : "_s;"));
            }
            for (const auto& d : decls) if (d.id == id && d.end == stop)
                r.emit("_Static_assert(!(__builtin_types_compatible_p(" + name + "_t," + d.name
                       + "_t) && __builtin_types_compatible_p(" + name + "_s," + d.name
                       + "_s)),\"duplicate OpenMP induction type\");");
            // Check both expressions at the declaration even for unused IDs.
            r.emit(local ? "if (0) {" : "static inline void " + name + "_check(void) {");
            r.emit(name + "_t omp_var={0}; " + name + "_s omp_step={0}; __ftl_omp_u64 omp_idx=0;");
            r.copy(inductor);
            r.emit("; omp_step = (");
            r.copy(collector);
            r.emit("); (void)omp_var; (void)omp_step; (void)omp_idx; }");
        }
        decls.push_back({id,stop,name,inductor,collector});
    }
}
