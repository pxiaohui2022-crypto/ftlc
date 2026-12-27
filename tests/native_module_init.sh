#!/bin/sh
# GCC and FTLC compile their own module interfaces. Only ELF objects cross
# the compiler boundary, including a primary, both partition kinds, a
# non-partition implementation unit and a client.
set -eu
export LC_ALL=C
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >alpha.cpp <<'EOC'
export module first.lib;
extern "C" int note(int);
static int helper(){return note(1);}
export int x=helper();
export const int scale=4;
export struct A {
    int value;
    A(int v):value(v){note(v);}
    ~A(){note(-value);}
};
export A a(2);
EOC
cat >private.cpp <<'EOC'
module use.lib:local;
import first.lib;
extern "C" int note(int);
int hidden=note(3)+x;
EOC
cat >public.cpp <<'EOC'
export module use.lib:data.v1;
import :local;
extern "C" int note(int);
export int part=note(4)+hidden;
export template<class T> int compute(T i){return i+x+hidden;}
EOC
cat >use.cpp <<'EOC'
export module use.lib;
export import :data.v1;
extern "C" int note(int);
static_assert(scale==4);
export int y=note(5)+part+hidden+x+a.value;
export int get();
EOC
cat >implementation.cpp <<'EOC'
module use.lib;
extern "C" int note(int);
int imp=note(6)+hidden+x;
int get(){return imp+y;}
EOC
cat >entry.cpp <<'EOC'
import use.lib;
extern "C" int note(int);
int main(){note(7);return !(part==8&&y==20&&get()==31&&compute(2)==7);}
EOC
cat > note.cpp <<'EOC'
#include <cstdio>
extern "C" int note(int i){std::printf("%d,",i);return i;}
EOC
cat > loader.cpp <<'EOC'
#include <dlfcn.h>
extern "C" int note(int);
int main() {
    for (int n=0;n<2;++n) {
        void* h = dlopen("./libuse.so", RTLD_NOW);
        if (!h) return 1;
        auto init = reinterpret_cast<void(*)()>(dlsym(h, "_ZGIW3useW3lib"));
        if (!init) return 2;
        init();
        init();
        note(7);
        if (dlclose(h)) return 3;
        note(8);
    }
}
EOC
"$host" -fPIC -c note.cpp -o note.o
"$host" -rdynamic loader.cpp note.o -ldl -o loader
for opt in -O0 -O3; do
    for unit in alpha private public use implementation entry; do
        "$host" -std=c++23 -fmodules-ts "$opt" -fPIC -c "$unit.cpp" -o "$unit.g.o"
        "$c" -std=c++23 -fmodules "$opt" -fPIC -c "$unit.cpp" -o "$unit.f.o"
        for compiler in g f; do
            nm -g -P "$unit.$compiler.o" | awk '/^_ZGI/{print $1,$2}' | sort >"$compiler.nm"
        done
        diff -u g.nm f.nm
    done
    readelf -Wr public.f.o | grep -q 'R_X86_64_64 .*_ZGIW3useW3libWP4dataW2v1 + 0'
    nm -g private.f.o | grep -q ' B _ZW3useW3lib6hidden$'
    nm -g use.f.o | grep -q ' U _ZW3useW3lib6hidden$'
    # The reverse link order requires _ZGI calls to enforce the dependency
    # chain. Every owner is also in .init_array and must run just once.
    for lib in f g; do
        for user in f g; do
            "$host" -Wl,--gc-sections,-z,text "entry.$user.o" "implementation.$user.o" \
                "use.$lib.o" "public.$lib.o" "private.$lib.o" "alpha.$lib.o" note.o -o run
            log=$(./run)
            test "$log" = '1,2,3,4,5,6,7,-2,'
        done
    done
    "$host" -shared -Wl,-z,text implementation.f.o use.f.o public.f.o private.f.o alpha.f.o -o libuse.so
    pass='1,2,3,4,5,6,7,-2,8,'
    log=$(./loader)
    test "$log" = "$pass$pass"
done
reject() {
    message=$1
    shift
    printf '%s\n' "$@" >bad.cpp
    rc=0
    "$c" -std=c++23 -fmodules -c bad.cpp -o bad.o >err 2>&1 || rc=$?
    test "$rc" -gt 0 && test "$rc" -lt 128 && grep -Eq "error:.*$message" err || { cat err; exit 1; }
}
reject hidden 'import use.lib;' 'int main(){return hidden;}'
reject scale 'import use.lib;' 'int main(){return scale;}'
reject 'import itself' 'module use.lib;' 'import use.lib;'
reject 'redefinition' 'module use.lib;' 'int y=0;'
reject 'implementation partition' 'export module use.lib;' 'export import :local;'
echo 'native module initializer tests passed'
