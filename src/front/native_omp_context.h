// MIT License, see LICENSE
// Requirements apply in lexical order, across otherwise unrelated functions.
// Keep this state local to the preprocessed translation unit. In particular,
// importing a BMI cannot change the order of subsequent unqualified atomics.
struct OmpRequirements {
    enum Feature : unsigned {
        Address = 1, Shared = 2, Reverse = 4, Allocators = 8, SelfMaps = 16, Atomic = 32
    };
    unsigned features = 0, queried = 0;
    int order = 0;
    bool implicit_atomic = false, device_seen = false;
    static unsigned feature(StringView name) {
        if (name == "atomic_default_mem_order") return Atomic;
        if (name == "unified_address") return Address;
        if (name == "unified_shared_memory") return Shared;
        if (name == "reverse_offload") return Reverse;
        if (name == "dynamic_allocators") return Allocators;
        if (name == "self_maps") return SelfMaps;
        return 0;
    }
    static int memory_order(StringView name) {
        return name == "seq_cst" ? 5 : name == "acq_rel" ? 4 : name == "relaxed" ? 0 : -1;
    }
    void parse(const Vec<Token>& ts, usize& i, u32 stop, SrcLoc loc) {
        auto at = [&](Tok t) { return i < ts.size() && ts[i].kind == t; };
        auto done = [&]() { return at(Tok::Ident) && ts[i].sym == stop; };
        auto name = [&]() {
            if (!at(Tok::Ident) || done()) fatal(loc, "expected OpenMP requirement");
            return interner().name(ts[i++].sym);
        };
        unsigned seen = 0;
        for (;;) {
            StringView clause = name();
            unsigned flag = feature(clause);
            if (!flag) fatal(loc, "unknown OpenMP requirement '{}'", clause);
            if (queried & flag) fatal(loc, "OpenMP requirement '{}' after context selector", clause);
            if (seen & flag) fatal(loc, "repeated OpenMP requirement '{}'", clause);
            if (flag == Atomic) {
                if (!at(Tok::LParen)) fatal(loc, "expected OpenMP atomic default memory order");
                ++i;
                int value = memory_order(name());
                if (value < 0 || !at(Tok::RParen)) fatal(loc, "invalid OpenMP atomic default memory order");
                ++i;
                if ((features & Atomic) && value != order) fatal(loc, "conflicting OpenMP atomic default memory orders");
                if (implicit_atomic) fatal(loc, "OpenMP atomic_default_mem_order after implicit-order atomic");
                order = value;
            } else if (device_seen && (flag & (Address | Shared | Reverse | SelfMaps)))
                fatal(loc, "OpenMP '{}' after device construct or routine", clause);
            seen |= flag;
            if (done()) break;
            if (at(Tok::Comma)) ++i;
        }
        ++i;
        features |= seen;
    }
};
