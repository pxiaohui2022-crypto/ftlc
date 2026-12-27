// Run with -std=c++20. Each BAD_* variant must fail to compile.
struct Cell { int value; };

int main() {
    auto read = [](const auto& c) { return c.value; };
    auto ref = [](auto& c) -> auto& { return c.value; };
    const Cell a{1};
    Cell b{2};
    int n = ref(a);
    n += read(b);
    ref(b) = n;
    if (b.value != 3 || &ref(b) != &b.value) return 1;
    auto fixed = [](auto& c) -> const auto& { return c.value; };
    if (&fixed(b) != &b.value) return 2;
    const auto plain = [](Cell& c) -> auto& { return c.value; };
    plain(b) += 1;
#ifdef BAD_INPUT
    ref(a) = 0;
#endif
#ifdef BAD_RETURN
    fixed(b) = 0;
#endif
#ifdef BAD_PLAIN
    auto view = [](Cell& c) -> auto const& { return c.value; };
    view(b) = 0;
#endif
    return b.value != 4;
}
