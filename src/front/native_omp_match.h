// MIT License, see LICENSE
#pragma once

struct OmpMatch {
    String constructs;
    Vec<u32> traits;
    usize condition = 0, condition_end = 0;
    usize device_arg = 0, device_end = 0;
    u64 score = 1;
    unsigned device = 0;
    bool compatible = true;
    bool dynamic() const { return condition_end || device_end; }
    static bool subset(StringView small, StringView big, u64* value = nullptr) {
        // Match the innermost possible subsequence, in lexical order.
        usize j = big.size();
        for (usize k = small.size(); k;) {
            --k;
            do {
                if (!j) return false;
                --j;
            } while (big[j] != small[k]);
            if (value) *value |= u64{1} << min<usize>(j, 59);
        }
        return true;
    }
    u64 rank(StringView active) const {
        u64 bits = 0;
        if (!compatible || !subset(constructs, active, &bits)) return 0;
        bits += u64(device) << min<usize>(active.size(), 60);
        return bits > UINT64_MAX - score ? UINT64_MAX : score + bits;
    }
    bool less_specific(const OmpMatch& other) const {
        if (traits.size() + constructs.size() >= other.traits.size() + other.constructs.size()) return false;
        if (dynamic() || !subset(constructs, other.constructs)) return false;
        for (u32 t : traits) if (!contains(other.traits, t)) return false;
        return true;
    }
};
