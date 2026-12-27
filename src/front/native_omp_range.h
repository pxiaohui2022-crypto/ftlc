// MIT License, see LICENSE
// Included in OmpLoopPlan. Schedule the random-access iterator; declare
// the user's range variable from its dereference in each logical iteration.
bool read_range(Dimension& d, const String& id) {
    usize p = i;
    int depth = 0;
    for (; p < in.size(); ++p) {
        Tok t = in[p].kind;
        if (!depth && t == Tok::Colon) break;
        if (t == Tok::Eof || t == Tok::Semi || t == Tok::Assign || t == Tok::LBrace) return false;
        depth += nesting(t);
        if (depth < 0) return false;
    }
    if (p == in.size()) return false;
    if (p-i < 2 || doacross || !ordered_arg.empty())
        fatal(loc, "invalid OpenMP range declaration or ordered depth");
    d.decl.assign(in.begin()+i,in.begin()+p);
    d.var = in[i];
    d.var.kind = Tok::Ident;
    d.var.spelling = 0;
    d.var.sym = interner().intern("__ftl_iter" + id);
    i = p+1;
    while (depth || kind() != Tok::RParen) {
        if (kind() == Tok::Eof || kind() == Tok::Semi || (kind() == Tok::Ident && in[i].sym == begin))
            fatal(loc, "unterminated OpenMP range expression");
        depth += nesting(kind());
        if (depth < 0) fatal(loc, "unbalanced OpenMP range expression");
        ++i;
    }
    if (p+1 == i) fatal(loc, "empty OpenMP range expression");
    d.range.assign(in.begin()+p+1,in.begin()+i);
    ++i;
    return true;
}

void emit_range(const Dimension& d) {
    String r = d.lo + "_range";
    emit("auto&& " + r + " = ");
    omp_c_marker(out,loc,"__ftl.omp.range");
    bool braced = d.range.front().kind == Tok::LBrace;
    if (!braced) emit("(");
    copy(d.range);
    if (!braced) emit(")");
    emit("; const auto " + d.lo + " = __ftl_omp_begin(" + r + ");"
         "const auto " + d.hi + " = __ftl_omp_end(" + r + ");"
         "using " + d.type + " = std::remove_cv_t<decltype(" + d.lo + ")>;"
         "const __ftl_omp_u64 " + d.count + " = __ftl_omp_distance(" + d.lo + "," + d.hi + ");");
}

void bind_range(const Dimension& d) {
    if (d.range.empty()) return;
    copy(d.decl);
    emit(" = *");
    out.push_back(d.var);
    emit(";");
}
