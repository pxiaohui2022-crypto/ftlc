#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }

cat > api.cppm <<'EOF'
module;
namespace api::inline v1::inline rev::core { constexpr int secret=21; }
export module api;
namespace lib { inline namespace v2 { constexpr int offset=2; } }
export namespace api::core {
    struct Data { int n; };
    int value() { return secret; }
    constexpr int twice() { return 2*secret; }
}
export namespace lib::v2 { int scale() { return offset; } }
EOF
build -c api.cppm -o api.o
cat > main.cpp <<'EOF'
import api;
using Record = api::core::Data;
using Record = api::v1::rev::core::Data;
static_assert(api::core::twice()==42);
int main() {
    Record x{api::core::value()};
    return x.n!=21 || api::v1::rev::core::value()*lib::scale()!=42;
}
EOF
build main.cpp api.o -o run
./run
for name in api::v1::rev::core::secret api::core::secret lib::v2::offset lib::offset; do
    printf 'import api;\nint n=%s;\n' "$name" > bad.cpp
    if build -c bad.cpp -o bad.o > err 2>&1; then echo "accepted $name"; exit 1; fi
    grep -q 'error:' err || { cat err; exit 1; }
done
echo 'native module inline namespace tests passed'
