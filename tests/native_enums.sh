#!/bin/sh
# Compare ordinary and module-owned enum signatures against the host ABI.
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >plain.hpp <<'EOF'
namespace art::palette {
enum class Shade : unsigned char { dark = 0, light = 231 };
enum class Offset : signed char { low = -93, high = 3 };
enum class Code : char16_t { glyph = 456 };
enum Legacy : unsigned short { wide = 65000 };
struct Key { enum class Kind : int { one = 1 }; };
int convert(Shade);
int convert(Offset);
int convert(Code);
int convert(Legacy);
int convert(Key::Kind);
int invoke(int (*cb)(Offset), Offset);
Shade choose(int);
Offset smallest();
int combine(Shade, Shade, const Offset&, const Offset*);
}
EOF
cat >plain.cpp <<'EOF'
#include "plain.hpp"
namespace art::palette {
int convert(Shade s) { return int(s); }
int convert(Offset s) { return int(s); }
int convert(Code s) { return int(s); }
int convert(Legacy s) { return int(s); }
int convert(Key::Kind s) { return int(s); }
int invoke(int (*cb)(Offset), Offset s) { return cb(s); }
Shade choose(int x) { return x ? Shade::light : Shade::dark; }
Offset smallest() { return Offset::low; }
int combine(Shade a, Shade b, const Offset& c, const Offset* d) {
    return int(a) + int(b) + int(c) + int(*d);
}
}
EOF
cat >use.cpp <<'EOF'
#include "plain.hpp"
int as_int(art::palette::Offset x) { return int(x); }
int main() {
    using namespace art::palette;
    Offset n = smallest();
    if (int(n) != -93 || convert(n) != -93 || convert(choose(1)) != 231) return 1;
    if (invoke(as_int, n) != -93) return 3;
    if (convert(Code::glyph) != 456 || convert(wide) != 65000 || convert(Key::Kind::one) != 1) return 2;
    return combine(Shade::dark, Shade::light, n, &n) != 45;
}
EOF
cat >types.cpp <<'EOF'
export module color.types;
export enum class Mode : unsigned short { large = 65000 };
export Mode identity(Mode m) { return m; }
export namespace color::paint {
    enum class Tint : signed short { first = -30000, second = 30000 };
}
EOF
cat >mix.cpp <<'EOF'
export module color.mix;
export import color.types;
export namespace color::paint {
    enum class Ink : unsigned char { blue = 250 };
    int mix(Tint a, Tint b, Ink i) { return int(b) - int(a) + int(i); }
}
EOF
cat >client.cpp <<'EOF'
import color.mix;
int main() {
    using namespace color::paint;
    if (int(identity(Mode::large)) != 65000) return 1;
    return mix(Tint::first, Tint::second, Ink::blue) != 60250;
}
EOF
for opt in -O0 -O3; do
    for f in plain use; do
        "$host" -std=c++23 -fPIC "$opt" -c "$f.cpp" -o "$f.g.o"
        "$c" --native-link -fnative-cxx -std=c++23 "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for f in types mix client; do
        "$host" -std=c++23 -fmodules-ts "$opt" -c "$f.cpp" -o "$f.g.o"
        "$c" --native-link -fmodules -std=c++23 "$opt" -c "$f.cpp" -o "$f.f.o"
    done
    for f in plain types mix; do
        for tool in g f; do
            nm -g -P --defined-only "$f.$tool.o" | awk '{print $1}' | sort >"$tool.names"
        done
        diff -u g.names f.names
    done
    for lib in f g; do
        "$host" -shared -Wl,-z,defs,-z,text "plain.$lib.o" -o libplain.so
        for caller in g f; do
            "$host" "use.$caller.o" -L. -lplain '-Wl,-rpath,$ORIGIN' -o run
            ./run
            "$host" "types.$lib.o" "mix.$lib.o" "client.$caller.o" -o run
            ./run
        done
    done
done
reject() {
    printf '%s\n' "$1" >bad.cpp
    if "$c" --native-link -fnative-cxx -std=c++23 -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -q 'unsupported .*\(definition\|signature\)' err
}
reject 'using E = enum : unsigned char { a }; int value(E e) { return int(e); }'
reject 'using E = enum : unsigned char { a }; void f(int (*cb)(E)) {}'
reject 'struct { enum class E : short { a }; } obj; int f(decltype(obj)::E e) { return int(e); }'
reject 'namespace { enum class E { a }; } int value(E e) { return int(e); }'
reject 'int f() { enum class E : short { a }; extern int value(E); return value(E::a); }'
echo 'native enum ABI tests passed'
