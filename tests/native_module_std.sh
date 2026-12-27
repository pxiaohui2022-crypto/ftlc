#!/bin/sh
# Keep std-only and compatibility exports separate, including in cached BMIs.
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
reject() {
    echo "$1" >reject.cpp
    rc=0
    build -c reject.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -Eq 'not visible (in the global namespace|through a private module import)' err || { cat err; exit 1; }
}
cat >api.cppm <<'EOF'
export module api;
export import std;
export inline int answer() { return std::abs(-42); }
EOF
build -c api.cppm -o api.o
cat >sound.cpp <<'EOF'
import api;
namespace app {
    struct Token {};
    static int strlen(Token){return 42;}
}
namespace nested {
    using namespace std;
    int n() {return strlen("abc");}
}
int main() {
    std::vector<int> row{35,7};
    if (std::accumulate(row.begin(),row.end(),0) != answer() || nested::n()!=3) return 1;
    if (strlen(app::Token{}) != answer()) return 2;
    { using std::size_t; using std::strlen; size_t n=strlen("xyz"); if(n!=3) return 3; }
    { using namespace std; size_t n=strlen("abc"); if(n!=3) return 4; }
    { auto strlen=[](int v){return v;}; if (strlen(42)!=42) return 5; }
    return 0;
}
EOF
build sound.cpp api.o -o sound
./sound
for unit in std api; do
    for expr in '::size_t n=42;' 'size_t n=42;' '::strlen("x");' '::printf("x");' 'abs(-42);' '::strcmp("x","x");' \
                '{using namespace std;} strlen("x");' 'using namespace std; ::strlen("x");'; do
        reject "import $unit;
int main(){ $expr }"
    done
done
reject 'import std;
namespace hidden { using namespace std; }
int main(){return strlen("abc")!=3;}'
echo 'export module bridge;
export import std.compat;' >bridge.cppm
build -c bridge.cppm -o bridge.o
cat >consumer.cpp <<'EOF'
import api;
import bridge;
int main() {
    char buf[32];
    ::size_t n=::strlen("xy");
    return n!=2 || ::snprintf(buf,sizeof(buf),"%d",::abs(-42))!=2 || ::strcmp(buf,"42");
}
EOF
build consumer.cpp api.o bridge.o -o consumer
./consumer
echo '#include <string.h>
import std;
int main(){return ::strlen("abc")!=3;}' >included.cpp
build included.cpp -o included
./included
# Exercise the standalone library as well. The self-hosted optimiser uses
# fabs(frexp(x, &e)) to recognise exact powers of two.
cat >fp.cpp <<'EOF'
volatile double number=-1.5;
volatile int integer=-7;
volatile double zero=-0.;
int main() {
    int e=0;
    if (std::fabs(std::frexp(number,&e))!=.75 || e!=1) return 1;
    if (std::fabs(number)!=1.5 || std::fabs(integer)!=7.) return 2;
    if (__builtin_bit_cast(unsigned long long, std::fabs(zero))!=0) return 3;
    double q=__builtin_bit_cast(double, 0xfff8000000001234ULL);
    return __builtin_bit_cast(unsigned long long, std::fabs(q))!=0x7ff8000000001234ULL;
}
EOF
for opt in -O0 -O3; do
    { echo '#include <cmath>'; cat fp.cpp; } >normal.cpp
    "$c" -std=c++23 "$opt" normal.cpp -o normal
    timeout 5 ./normal
    { echo 'import std;'; cat fp.cpp; } >imported.cpp
    build "$opt" imported.cpp -o imported
    timeout 5 ./imported
done
reject '#include <string.h>
import std;
int main(){return ::printf("x");}'
reject '#include <cstdio>
import std;
int main(){return ::strlen("x");}'
reject '#include <stdint.h>
import std;
int main(){::size_t n=1; return n;}'
echo '#include <stdint.h>
#include <math.h>
import std;
int main(){::int32_t x=4; return ::sqrt(x)!=2. || ::sqrtf(9.f)!=3.f || ::fabsf(-2.f)!=2.f;}' >math.cpp
build math.cpp -o math
./math
# A provider's global-fragment headers must be available to its own body
# during separate code generation, without affecting the importer.
echo 'module;
#include <string.h>
export module private_h;
export import std;
export inline int length(){return ::strlen("abc");}' >private.cppm
build --precompile private.cppm -o private.pcm
build -c private.pcm -o private.o
echo 'import private_h;
int main(){return length()!=3;}' >query.cpp
build -fmodule-file=private_h=private.pcm query.cpp private.o -o query
./query
build -c private.cppm -o private.o
reject 'import private_h;
int main(){return ::strlen("abc");}'
# A re-exported header unit, unlike a global fragment, contributes its
# explicitly included declarations to the importer.
build -x c++-system-header string.h
echo 'export module public_h;
export import std;
export import <string.h>;' >public.cppm
build -c public.cppm -o public.o
echo 'import public_h;
int main(){return ::strlen("abc")!=3;}' >query.cpp
build query.cpp public.o -o query
./query
reject 'import public_h;
int main(){return ::printf("x");}'
for mod in std std.compat; do
    echo "export module detail;
import $mod;
export inline int inner(){return std::abs(-42);}" >detail.cppm
    echo 'export module facade;
export import detail;' >facade.cppm
    build -c detail.cppm -o detail.o
    build -c facade.cppm -o facade.o
    echo 'import facade;
namespace app {
    namespace std { static int f(){return 42;} }
    int call(){return std::f();}
}
int main(){return inner()!=42 || app::call()!=42;}' >call.cpp
    build call.cpp detail.o facade.o -o call
    ./call
    for expr in '::size_t n=42;' 'std::size_t n=42;' '::abs(-42);' 'std::strlen("x");' 'std::vector<int> row;' 'using namespace std;'; do
        reject "import facade;
int main(){ $expr }"
    done
    echo '#include <vector>
import facade;
int main(){std::vector<int> v{42}; return inner()!=v[0];}' >explicit.cpp
    build explicit.cpp detail.o facade.o -o explicit
    ./explicit
done
echo 'native standard module visibility tests passed'
