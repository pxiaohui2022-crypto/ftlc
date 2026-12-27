// MIT License, see LICENSE
// Included inside OmpLoopPlan. Permute physical loop axes before assigning
// work. Reversal changes the original point ordinal, never the trip count.
Vec<usize> permutation, source_order;
bool reversed = false;

usize point_levels() const {
    return transforms.front().order_only ? 0 : transforms.size();
}

usize read_order(usize needed) {
    if (!transforms.empty()) fatal(loc, "unsupported stacked OpenMP loop reordering");
    reversed = word("reverse");
    ++i;
    Transform tr;
    tr.order_only = true;
    auto done = [&] { return kind() == Tok::Ident && in[i].sym == end; };
    while (!done()) {
        if (!reversed && permutation.empty() && word("permutation")) {
            ++i;
            take(Tok::LParen);
            auto args = read(Tok::RParen);
            usize start = 0;
            int depth = 0;
            for (usize k = 0; k <= args.size(); ++k) {
                if (k == args.size() || (!depth && args[k].kind == Tok::Comma)) {
                    usize axis = literal_count(Vec<Token>(args.begin()+start,args.begin()+k))-1;
                    permutation.push_back(axis);
                    start = k+1;
                } else depth += nesting(args[k].kind);
            }
            if (permutation.size() < 2) fatal(loc, "OpenMP interchange requires at least two axes");
            Vec<bool> used(permutation.size());
            for (usize k : permutation) {
                if (k >= used.size() || used[k]) fatal(loc, "invalid OpenMP permutation");
                used[k] = true;
            }
        } else if (tr.order_only && word("apply")) {
            ++i;
            take(Tok::LParen);
            if (word(reversed ? "reversed" : "interchanged")) {
                ++i;
                if (kind() == Tok::LParen) {
                    ++i;
                    if (literal_count(read(Tok::RParen)) != 1)
                        fatal(loc, "expected the first generated OpenMP loop");
                }
                take(Tok::Colon);
            }
            if (!word("tile") && !word("unroll")) fatal(loc, "unsupported OpenMP apply transformation");
            tr = parse_transform(transform_only);
            take(Tok::RParen);
        } else fatal(loc, "unexpected OpenMP loop reordering clause");
        if (kind() == Tok::Comma && (++i,done())) fatal(loc, "missing OpenMP clause");
    }
    ++i;
    if (!reversed && permutation.empty()) permutation = {1,0};
    usize axes = reversed ? 1 : permutation.size();
    if (!tr.order_only && (tr.sizes.size() > axes || transform_first + tr.sizes.size() < needed))
        fatal(loc, "mismatched OpenMP apply transformation depth");
    transforms.push_back(std::move(tr));
    return max(needed,transform_first+axes);
}

void permute_dimensions() {
    Vec<Dimension> source = std::move(dims);
    source_order.resize(source.size());
    for (usize k = 0; k < source.size(); ++k) {
        usize original = k;
        if (k >= transform_first && k-transform_first < permutation.size())
            original = transform_first + permutation[k-transform_first];
        source_order[original] = k;
        dims.push_back(std::move(source[original]));
    }
}
