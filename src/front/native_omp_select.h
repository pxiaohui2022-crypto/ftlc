// MIT License, see LICENSE
// Select before lowering. Keep directive arguments and dynamic tests as
// tokens so ordinary name lookup, side effects and source locations survive.
static StringView omp_word(const Token& t) {
    if (t.kind == Tok::Ident) return interner().name(t.sym);
    if (t.kind >= Tok::KwInt && t.kind <= Tok::KwNoexcept) return keyword_text(t.kind);
    return {};
}
static char omp_trait(StringView s) {
    return s == "target" ? 't' : s == "teams" ? 'T' : s == "parallel" ? 'p'
         : s == "for" ? 'f' : s == "simd" ? 's' : s == "dispatch" ? 'd' : 0;
}

#include "front/native_omp_match.h"

struct OmpSelector {
    const LexResult& lx;
    const Vec<Token>& in;
    usize& i;
    usize end;
    OmpRequirements& req;
    SrcLoc loc;
    Tok kind() const { return i < end ? in[i].kind : Tok::Eof; }
    bool word(StringView s) const { return i < end && omp_word(in[i]) == s; }
    bool eat(Tok k) {
        if (kind() != k) return false;
        ++i;
        return true;
    }
    void need(Tok k) {
        if (!eat(k)) fatal(loc, "malformed OpenMP context selector");
    }
    StringView name(bool literal = false) {
        if (literal && kind() == Tok::StrLit) return lx.strings[in[i++].str];
        StringView s = i < end ? omp_word(in[i]) : StringView{};
        if (s.empty()) fatal(loc, "expected a name in OpenMP context selector");
        ++i;
        return s;
    }
    bool number(i64& value) {
        Token t{};
        if (word("true")) value = 1;
        else if (word("false")) value = 0;
        else if (kind() == Tok::IntLit) value = in[i].ival;
        else if (kind() == Tok::PPNumber && plain_int_literal(lx.strings[in[i].str], t)) value = t.ival;
        else return false;
        ++i;
        return true;
    }
    // The host backend has a single target. ISA traits refer to the selected
    // compilation target, never to the CPU running the compiler.
    bool accepts(StringView set, StringView tag, StringView value) const {
        if (set == "implementation")
            return tag == "vendor" && (value == "ftlc" || value == "rysana");
        if (tag == "kind") return value == "host" || value == "cpu" || value == "any";
        if (tag == "arch") return target_is_x64 && (value == "x86" || value == "x86_64" || value == "amd64");
        if (tag == "isa") return lex_options.omp_isa && lex_options.omp_isa(value, lex_options.omp_target);
        return false;
    }
    void property(OmpMatch& m, StringView set, StringView tag) {
        if (set == "construct") {
            char trait = omp_trait(tag);
            if (!trait) fatal(loc, "invalid OpenMP construct selector '{}'", tag);
            m.constructs += trait;
            return;
        }
        need(Tok::LParen);
        bool machine = set == "device" || set == "target_device";
        if (word("score")) {
            if (machine) fatal(loc, "score on OpenMP device selector");
            ++i;
            need(Tok::LParen);
            i64 score;
            if (!number(score) || score < 0 || u64(score) > UINT64_MAX - m.score)
                fatal(loc, "invalid OpenMP selector score");
            m.score += u64(score);
            need(Tok::RParen);
            need(Tok::Colon);
        }
        if ((set == "user" && tag == "condition") || (set == "target_device" && tag == "device_num")) {
            usize start = i;
            i64 value;
            if (tag == "condition" && number(value) && kind() == Tok::RParen) m.compatible &= value != 0;
            else {
                i = start;
                usize depth = 0;
                while (i < end && (depth || kind() != Tok::RParen)) {
                    if (kind() == Tok::LParen) ++depth;
                    if (kind() == Tok::RParen) --depth;
                    ++i;
                }
                if (start == i || depth) fatal(loc, "invalid OpenMP selector expression");
                if (tag == "condition") m.condition = start, m.condition_end = i;
                else m.device_arg = start, m.device_end = i;
            }
        } else if (set == "implementation" && (tag == "requires" || tag == "atomic_default_mem_order")) {
            do {
                bool atomic = tag == "atomic_default_mem_order";
                StringView key = atomic ? tag : name();
                unsigned f = OmpRequirements::feature(key);
                if (!f) fatal(loc, "unknown OpenMP requirement '{}'", key);
                req.queried |= f;
                if (f == OmpRequirements::Atomic) {
                    if (!atomic) need(Tok::LParen);
                    int order = OmpRequirements::memory_order(name());
                    if (order < 0) fatal(loc, "invalid OpenMP atomic order selector");
                    if (!atomic) need(Tok::RParen);
                    m.compatible &= order == req.order;
                }
                if (!atomic) m.compatible &= bool(req.features & f);
                m.traits.push_back(interner().intern(key));
            } while (tag == "requires" && eat(Tok::Comma));
        } else {
            unsigned mask = tag == "kind" ? 1 : tag == "arch" ? 2 : tag == "isa" ? 4 : 0;
            if (machine ? !mask : set != "implementation" || (tag != "vendor" && tag != "extension"))
                fatal(loc, "invalid OpenMP trait selector '{}'", tag);
            bool any = false, multiple = false;
            do {
                StringView value = name(true);
                if (tag == "kind" && value == "any") any = true;
                if (!accepts(set, tag, value)) m.compatible = false;
                m.traits.push_back(interner().intern(String(set) + "." + String(tag) + "." + String(value)));
                multiple |= kind() == Tok::Comma;
            } while (eat(Tok::Comma));
            if (any && multiple) fatal(loc, "OpenMP kind(any) cannot be combined with another kind");
            if (!any) m.device |= mask;
        }
        need(Tok::RParen);
    }
    OmpMatch parse() {
        OmpMatch m;
        UnorderedSet<u32> sets;
        do {
            StringView set = name();
            if (set != "device" && set != "target_device" && set != "implementation" && set != "user" && set != "construct")
                fatal(loc, "invalid OpenMP selector set '{}'", set);
            if (!sets.insert(interner().intern(set)).second) fatal(loc, "repeated OpenMP selector set");
            need(Tok::Assign);
            need(Tok::LBrace);
            UnorderedSet<u32> selectors;
            do {
                StringView tag = name();
                if (set != "construct" && !selectors.insert(interner().intern(tag)).second)
                    fatal(loc, "duplicate OpenMP selector '{}'", tag);
                property(m,set,tag);
            } while (eat(Tok::Comma));
            need(Tok::RBrace);
        } while (eat(Tok::Comma));
        return m;
    }
};
