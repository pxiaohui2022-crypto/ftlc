// MIT License, see LICENSE
#pragma once
#include "support/common.h"

namespace Ftl::UnicodeNames {
struct Pattern {
    StringView prefix;
    u32 first, last;
};

#include "front/unicode_names.inc"

inline constexpr u32 missing = 0x110000;

inline u32 hangul(StringView s) {
    // UAX #44, derivation of the Name property. The leading consonant
    // and the trailing consonant can each have an empty short name.
    for (u32 l = 0; l < std::size(leading); ++l) {
        if (!s.starts_with(leading[l])) continue;
        auto rest = s.substr(leading[l].size());
        for (u32 v = 0; v < std::size(vowels); ++v) {
            if (!rest.starts_with(vowels[v])) continue;
            auto tail = rest.substr(vowels[v].size());
            for (u32 t = 0; t < std::size(trailing); ++t)
                if (tail == trailing[t]) return 0xac00 + (l * 21 + v) * 28 + t;
        }
    }
    return missing;
}

inline u32 digit(char c) { return u32(c - '#' - (c > '?') - (c > '\\')); }

inline u32 lookup(StringView name) {
    if (name.empty() || name.size() > max_name) return missing;
    constexpr StringView syllable = "HANGUL SYLLABLE ";
    if (name.starts_with(syllable)) return hangul(name.substr(syllable.size()));
    for (const auto& pattern : patterns) {
        if (!name.starts_with(pattern.prefix)) continue;
        auto suffix = name.substr(pattern.prefix.size());
        if (suffix.size() < 4 || suffix.size() > 6 || (suffix.size() > 4 && suffix[0] == '0')) break;
        u32 code = 0;
        for (char c : suffix) {
            if (c >= '0' && c <= '9') code = code * 16 + u32(c - '0');
            else if (c >= 'A' && c <= 'F') code = code * 16 + u32(c - 'A' + 10);
            else { code = missing; break; }
        }
        if (code >= pattern.first && code <= pattern.last) return code;
    }

    // Each block starts with an uncompressed key. Find the last block
    // starting at or before name, then reconstruct at most 64 entries.
    usize lo = 0, hi = std::size(blocks) - 1;
    while (lo + 1 < hi) {
        usize mid = (lo + hi) / 2;
        auto start = entries + blocks[mid];
        if (StringView(start + 2, digit(start[1])) <= name) lo = mid;
        else hi = mid;
    }
    const char* p = entries + blocks[lo];
    const char* end = entries + blocks[lo + 1];
    char key[max_name];
    u32 code = 0;
    while (p < end) {
        u32 keep = digit(*p++), n = digit(*p++);
        std::memcpy(key + keep, p, n);
        p += n;
        // Base 45, low group first. The upper half of the alphabet
        // indicates continuation. Odd deltas are negative.
        u32 d = 0;
        for (u32 scale = 1;; scale *= 45) {
            u32 part = digit(*p++);
            d += scale * (part % 45);
            if (part < 45) break;
        }
        code += d & 1 ? ~u32(d / 2) : d / 2;
        int diff = StringView(key, keep + n).compare(name);
        if (!diff) return code;
        if (diff > 0) break;
    }
    return missing;
}
}
