#!/bin/sh
set -eu
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > view.cpp <<'EOF'
#include <array>
#include <cstddef>
#include <mdspan>
#include <type_traits>
using I = std::size_t;
using Grid = std::extents<I, 2, 3>;
using Scalar = std::extents<I>;
using Mixed = std::extents<I, 2, std::dynamic_extent, 3>;
using Dynamic = std::dextents<I, 3>;
using Full = std::mdspan<int, Dynamic>;
using Fixed = std::mdspan<int, Grid>;
using Strided = std::mdspan<int, Grid, std::layout_stride>;

// FTLC's storage budget for pointer-sized indices, not a portable ABI.
static_assert(std::is_empty_v<Grid> && std::is_empty_v<Fixed::mapping_type>);
static_assert(sizeof(Fixed) == sizeof(int*));
static_assert(sizeof(Full) == sizeof(int*) + 3 * sizeof(I));
static_assert(sizeof(std::mdspan<int, Mixed>) == sizeof(int*) + sizeof(I));
static_assert(sizeof(Strided) == sizeof(int*) + 2 * sizeof(I));
static_assert(sizeof(std::mdspan<int, Scalar, std::layout_stride>) == sizeof(int*));
static_assert(std::is_trivially_copyable_v<Full>);

struct Shift {
    using element_type = int;
    using reference = int&;
    using data_handle_type = int*;
    using offset_policy = Shift;
    I delta;
    int& access(int* p, I i) const noexcept { return p[i + delta]; }
    int* offset(int* p, I i) const noexcept { return p + i; }
};

int main() {
    int a[24]{};
    Full v(a, 2, 4, 3);
    std::mdspan<const int, Dynamic> copy(v);
    v[1, 3, 2] = 17;
    if (copy[1, 3, 2] != 17 || a[23] != 17 || copy.stride(0) != 12) return 1;
    Fixed fixed(a);
    fixed[1, 1] = 7;
    if (a[4] != 7 || fixed.size() != 6) return 2;
    std::mdspan<int, Mixed, std::layout_left> left(a, 4);
    left[0, 2, 1] = 8;
    if (a[12] != 8 || left.extent(1) != 4 || left.stride(2) != 8) return 3;
    Strided view(a, Strided::mapping_type(Grid{}, std::array<I, 2>{7, 2}));
    view[1, 2] = 9;
    if (a[11] != 9 || view.mapping().required_span_size() != 12) return 4;
    std::mdspan<int, Scalar, std::layout_stride> scalar(a, std::layout_stride::mapping<Scalar>{});
    scalar[] = 5;
    if (a[0] != 5 || scalar.size() != 1) return 5;
    std::mdspan<int, Grid, std::layout_right, Shift> shifted(a, Grid{}, Shift{3});
    auto saved = shifted;
    saved[1, 0] = 6;
    if (a[6] != 6 || saved.accessor().delta != 3 || saved.data_handle() != a) return 6;
}
EOF
for opt in -O0 -O3; do
    "$c" -std=c++26 "$opt" view.cpp -o view
    ./view
done
echo 'mdspan layout tests passed'
