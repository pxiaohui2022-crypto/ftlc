#!/bin/sh
# The compilers share ELF objects, never the serialized module interfaces.
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
host=${CXX:-g++-16}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
build() { "$c" -std=c++26 -fmodules "$@"; }
reference() { "$host" -std=c++26 -fmodules "$@"; }
reject() {
    pat=$1
    shift
    rc=0
    build "$@" >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q "$pat" err || { cat err; exit 1; }
}
cat >api.cppm <<'EOF'
export module api;
export import <vector>;
export int grow(std::vector<int>& row) { row.push_back(7); return row.front()+row.back(); }
EOF
cat >client.cpp <<'EOF'
import api;
int main() { std::vector<int> row{35}; return grow(row)!=42 || row.size()!=2 || row[1]!=7; }
EOF
reject 'compiled interface' -c api.cppm -o api.o
reject 'cannot find header unit' -x c++-system-header no_such_header
build -x c++-system-header vector
set -- .ftlc-modules/header-*.fmi
test "$#" = 1 && test -s "$1"
vector=$1
build -c api.cppm -o api.f.o
build -MD -MF client.d -c client.cpp -o client.f.o
grep -Fq "$vector" client.d
reference -x c++-system-header vector
reference -c api.cppm -o api.g.o
reference -c client.cpp -o client.g.o
for provider in api.f.o api.g.o; do
    for caller in client.f.o client.g.o; do
        build "$provider" "$caller" -o run
        ./run
    done
done
cp "$vector" backup
head -c 20 backup >"$vector"
reject 'invalid or incompatible' -c client.cpp -o bad.o
cp backup "$vector"
reject 'invalid or incompatible' -fstrict-std -c api.cppm -o bad.o
cat >std.cpp <<'EOF'
import std;
int main() {
    std::vector<int> values{35,7};
    std::string name{"answer"};
    return values[0]+values[1]!=42 || name.size()!=6;
}
EOF
build std.cpp -o std
./std
mkdir inc
echo '#define PICKED 42
inline constexpr int value=PICKED;' >inc/vector
build -Iinc -fmodule-header=system vector -o local.fmi
echo 'import <vector>;
#if PICKED != 42
#error ignored search path
#endif
int main(){return value!=42;}' >local.cpp
build -Iinc -fmodule-file=vector=local.fmi local.cpp -o local
./local
reject 'invalid or incompatible' -fmodule-file=vector=local.fmi -c api.cppm -o bad.o
echo 'native system header unit tests passed'
