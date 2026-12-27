#!/bin/sh
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }

# Namespaces have a shared identity. A public alias or directive can
# find later extensions, but cannot export a provider's internal names.
cat > api.cppm <<'EOF'
export module api;
namespace { constexpr int local=42; }
export constexpr int answer() { return local; }
export namespace pub { inline constexpr int n=42; }
namespace details { constexpr int secret=7; using namespace pub; }
namespace empty {}
export namespace access = details;
export namespace before { using namespace empty; }
export namespace facade { using namespace details; }
EOF
build -c api.cppm -o api.o
cat > main.cpp <<'EOF'
import api;
namespace empty { using Value=int; }
namespace details { using namespace pub; constexpr int added=42; }
using namespace facade;
static_assert(answer()==42 && access::added==42 && facade::added==42);
static_assert(access::n==42 && added==42 && n==42);
int main() { before::Value x=42; return x!=answer(); }
EOF
build main.cpp api.o -o run
./run
for decl in 'int x=local;' 'int x=access::secret;' 'int x=facade::secret;' 'int x=access::n;' \
            'namespace test=details;' 'using namespace empty;' 'using namespace facade; int x=n;' \
            'using namespace facade; int x=secret;'; do
    printf 'import api;\n%s\n' "$decl" > bad.cpp
    if build -c bad.cpp -o bad.o > err 2>&1; then echo "accepted $decl"; exit 1; fi
    grep -q 'error:' err || { cat err; exit 1; }
done
echo 'native module namespace tests passed'
