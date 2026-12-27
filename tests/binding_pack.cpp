// Compile with -std=c++26. Each BAD_* variant must be rejected.
struct Pair { int x, y; };
struct Record { int x; short y; int z; long w; };

template<class T> constexpr int sum(const T& t) {
    const auto& [...xs] = t;
    return (0 + ... + xs) + sizeof...(xs);
}

template<class T> int update(T& t) {
    auto& [first, ...middle, last] = t;
    ((middle += 3), ...);
    return first * 10 + last + sizeof...(middle);
}

template<class T> int copy(T t) {
    auto [...head, tail] = t;
    ((head += 5), ...);
    auto& [a, ...rest] = t;
    return (0 + ... + head) + tail - a - (0 + ... + rest);
}

static_assert(sum(Record{1, 2, 3, 4}) == 14);
static_assert(sum(Pair{1, 2}) == 5);

template<class T> int shadow(T t) {
    int xs = 1;
    {
        auto [...xs] = t;
        if ((0 + ... + xs) != 7) return 0;
    }
    return xs;
}

template<class T> void check(T& t) {
#if defined(BAD_ARITY)
    auto [a, b, c, ...rest] = t;
#elif defined(BAD_MULTIPLE)
    auto [...a, ...b] = t;
#elif defined(BAD_CONST)
    const auto& [...xs] = t;
    ((xs = 0), ...);
#elif defined(BAD_DUPLICATE)
    auto [a, ...a] = t;
#endif
}

int main() {
    Pair p{3, 4};
    Record r{1, 2, 3, 4};
    int a[]{1, 2, 3, 4};
    check(p);
    if (shadow(p) != 1) return 5;
    if (sum(p) != 9 || update(p) != 34 || p.x != 3 || p.y != 4) return 1;
    if (update(r) != 16 || r.y != 5 || r.z != 6 || sum(r) != 20) return 2;
    if (update(a) != 16 || a[1] != 5 || a[2] != 6 || sum(a) != 20) return 3;
    if (copy(r) != 15 || copy(p) != 5) return 4;
    return 0;
}
