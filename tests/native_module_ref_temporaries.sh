#!/bin/sh
# A constant reference can alias the provider's temporary in another TU.
# The ELF name must match the same object, not another literal with equal bits.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >model.cpp <<'EOF'
export module model;
export const int& first=42;
export namespace ns {const int& other=42;}
export inline const double& shared=3.25;
export int&& mutable_ref=17;
export int count;
int make(){return ++count;}
export const int& dynamic=make();
export const int* address(){return &first;}
export const double* where(){return &shared;}
export double inspect(const double* p){return *p;}
export int read(){return mutable_ref;}
EOF
cat >user.cpp <<'EOF'
import model;
constexpr const int& x=first;
constexpr auto& y=ns::other;
constexpr auto& z=shared;
constexpr auto& k=mutable_ref;
const int* saved=&x;
int main(){
    if(&x!=&first || &x!=address() || &x==&y || &y!=&ns::other)return 1;
    if(saved!=address() || *saved!=42 || y!=42)return 2;
    // Force a load from the actual linked object in both compiler directions.
    if(&z!=where() || inspect(&z)!=3.25 || &k!=&mutable_ref || k!=17)return 3;
    k=91;
    if(read()!=91 || count!=1 || dynamic!=1)return 4;
}
EOF
for opt in -O0 -O3; do
    for unit in model user; do
        "$host" -std=c++23 -fmodules-ts -fPIC "$opt" -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules -Werror=static-assert-unchecked -fPIC "$opt" -c "$unit.cpp" -o "$unit.f.o"
    done
    for side in g f; do
        nm -P -g --defined-only "model.$side.o" | awk '/^_ZGR/{print $1,$4}' | sort >"$side.names"
        nm -P -g "user.$side.o" | grep -q '^_ZGRW5model5first_ U'
    done
    test "$(wc -l <g.names)" -eq 5
    cmp g.names f.names
    for a in g f; do
        for b in g f; do
            "$host" -Wl,-z,text "model.$a.o" "user.$b.o" -o run
            ./run
        done
    done
done
cat >constant.cpp <<'EOF'
import model;
constexpr auto& value=shared;
static_assert(value==3.25 && first==42 && ns::other==42);
EOF
"$c" -std=c++23 -fmodules -Werror=static-assert-unchecked -c constant.cpp -o constant.o
cat >bad.cpp <<'EOF'
import model;
static_assert(mutable_ref==17);
EOF
if "$host" -std=c++23 -fmodules-ts -c bad.cpp -o bad.o 2>ref.log; then exit 1; fi
if "$c" -std=c++23 -fmodules -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'non-constant condition for static assertion' err
echo 'native module reference temporary tests passed'
