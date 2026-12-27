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
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q 'not visible in the global namespace' err || { cat err; exit 1; }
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
echo 'native standard module visibility tests passed'
