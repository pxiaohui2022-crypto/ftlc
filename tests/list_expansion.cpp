// Run with -std=c++26. Each BAD_* define should be rejected separately.
#include <initializer_list>
#include <type_traits>

template<int... I>
constexpr int digits() {
    int n = 0;
    template for (constexpr int i : {I...}) {
        n = n * 10 + std::integral_constant<int, i>::value;
    }
    return n;
}
static_assert(digits<3, 1, 4>() == 314);
static_assert(digits<>() == 0);

struct Guard {
    int& count;
    ~Guard() { ++count; }
};

int main(int argc, char**) {
    int i = 7, sum = 0, visits = 0;
    for (int k = 0; k < 2; ++k) {
        template for (constexpr unsigned i : {1u, 2u, 3u, 4u, 5u}) {
            Guard guard{visits};
            if (i == 2) continue;
            if (i == 4) break;
            sum += i;
        }
    }
    if (sum != 8 || visits != 8 || i != 7) return 1;
    int nested = 0;
    template for (constexpr auto a : {1, 2L}) {
        template for (constexpr int b : {a, a+1}) nested += a*b;
    }
    if (nested != 13 || digits<4, 2>() != 42) return 2;
#ifdef BAD_RUNTIME
    template for (constexpr int j : {argc, 1}) sum += j;
#endif
#ifdef BAD_WRITE
    template for (constexpr int j : {0, 1}) j = 2;
#endif
    (void)argc;
    return 0;
}
