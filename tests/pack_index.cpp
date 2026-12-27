// Compile with -std=c++26. Each BAD_* variant must be rejected.
#include <type_traits>
#include <utility>

template<unsigned I, class... Ts>
using element = Ts...[I];

template<unsigned I, class... Ts>
constexpr decltype(auto) get_at(Ts&&... xs) {
    return std::forward<Ts...[I]>(xs...[I]);
}

template<class... Ts>
constexpr auto last(Ts... xs) {
    return xs...[sizeof...(xs) - 1];
}

static_assert(std::is_same_v<element<1, char, const double&, int>, const double&>);
static_assert(std::is_same_v<element<0, char, double>, char>);
static_assert(std::is_same_v<element<2, char, double, int>, int>);
static_assert(sizeof(element<1, char, double, int>) == sizeof(double));
static_assert(last(1, 2, 3) == 3);

template<int... Ns>
constexpr int second() {
    return std::integral_constant<int, Ns...[1]>::value;
}

template<unsigned... Is, class... Ts>
constexpr auto sum_at(Ts... xs) {
    return (xs...[Is] + ...);
}

static_assert(second<4, 9>() == 9);
static_assert(sum_at<2, 0>(1, 2, 4) == 5);

int main() {
    int a = 2, b = 5;
    get_at<1>(a, b) = 9;
#if defined(BAD_TYPE)
    using Bad = element<2, int, char>;
#elif defined(BAD_VALUE)
    return last();
#elif defined(BAD_RUNTIME)
    auto f = [](int i, auto... xs) { return xs...[i]; };
    return f(a, 1, 2);
#endif
    return a != 2 || b != 9 || get_at<1>('a', 2.5, 3) != 2.5 || second<4, 9>() != 9 || sum_at<2, 0>(1, 2, 4) != 5;
}
