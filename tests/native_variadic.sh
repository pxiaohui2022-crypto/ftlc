#!/bin/sh
# A separately compiled C callee consumes the host va_list.
set -eu
export LC_ALL=C
c=$(realpath "$(command -v "$1")")
cc=${CC:-cc}
cxx=${CXX:-c++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >host.c <<'EOF'
#include <stdarg.h>
double read_values(int count, ...) {
    va_list a;
    va_start(a, count);
    double result = 0;
    for (int i=0; i<count; ++i) {
        int n=va_arg(a,int);
        double x=va_arg(a,double);
        result += n*x;
    }
    va_end(a);
    return result;
}
EOF
cat >use.cpp <<'EOF'
#include <cstdio>
#include <cstring>
extern "C" double read_values(int count, ...);
extern "C" double tail(double x) { return read_values(2,(char)2,3.5f,(short)7,x); }
int main() {
    if (tail(5)!=42 || read_values(0)!=0) return 1;
    if (read_values(10,1,1.,2,2.,3,3.,4,4.,5,5.,6,6.,7,7.,8,8.,9,9.,10,10.)!=385) return 2;
    char buf[8];
    int n = std::snprintf(buf, sizeof(buf), "%d-%.1f-%s", 42, 3.5f, "hello");
    if (n!=12 || std::strcmp(buf, "42-3.5-")) return 3;
    if (std::sprintf(buf, "%d", 42)!=2 || std::strcmp(buf,"42")) return 4;
}
EOF
"$cc" -O2 -c host.c -o host.o
"$cxx" -std=c++23 use.cpp host.o -o ref
./ref
for level in -O0 -O3; do
    "$c" --native-link -fnative-cxx -std=c++23 "$level" -c use.cpp -o use.o
    nm -u use.o | grep -q ' U read_values$'
    nm -u use.o | grep -q ' U snprintf$'
    "$cxx" use.o host.o -o run
    ./run
done
cat >compat.cpp <<'EOF'
import std.compat;
int main(int argc,char**) {
    char buf[12];
    if (::snprintf(buf,sizeof(buf),"%d-%.1f",42,3.5)!=6 || ::strcmp(buf,"42-3.5")) return 1;
    if (::abs(-42*argc)!=42 || ::labs(-42L*argc)!=42 || ::llabs(-42LL*argc)!=42) return 2;
}
EOF
"$c" -std=c++26 -fmodules compat.cpp -o compat
./compat
cat >bad.cpp <<'EOF'
struct Record { int a; double b; };
extern "C" double read_values(int, ...);
double bad(Record r) { return read_values(1,r); }
EOF
rc=0
"$c" --native-link -fnative-cxx -c bad.cpp -o bad.o >err 2>&1 || rc=$?
test "$rc" -gt 0 && test "$rc" -lt 128 && grep -q 'unsupported native variadic argument' err || { cat err; exit 1; }
echo 'native variadic ABI tests passed'
