#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat >library.cpp <<'EOF'
#include <string>
#include <stdexcept>
extern "C" void record(int);
struct Guard {int id; ~Guard(){record(id);}};
void diagnostic(int n, const char* p) {
    Guard outer{1}, inner{2};
    if(n==0) throw std::runtime_error(std::string("an allocation for the initial prefix: ")+p);
    std::string local(p);
    if(n==1) throw std::invalid_argument(local);
    if(n==2) throw std::runtime_error{local+" longer suffix"};
    throw std::logic_error("a prefix longer than the inline capacity: "+local);
}
void temporary(const char* p) {
    throw std::runtime_error(std::string("another heap allocated prefix: ")+p);
}
int handled(const char* p) {
    try { throw std::invalid_argument(std::string("abc: ")+p); }
    catch(const std::logic_error& e) { return e.what()[5]; }
}
EOF
cat >host.cpp <<'EOF'
#include <cstring>
#include <new>
#include <cstdlib>
#include <string>
#include <stdexcept>
#include <typeinfo>
void diagnostic(int,const char*);
void temporary(const char*);
int handled(const char*);
static int baseline, live, attempts, fail, trace, bad_order;
static int raw, released;
extern "C" void* __cxa_allocate_exception(unsigned long) noexcept;
extern "C" void __cxa_free_exception(void*) noexcept;
extern "C" void* __wrap___cxa_allocate_exception(unsigned long n) {
    ++raw;
    return __cxa_allocate_exception(n);
}
extern "C" void __wrap___cxa_free_exception(void* p) {
    ++released;
    __cxa_free_exception(p);
}
void* operator new(unsigned long n) {
    if(++attempts==fail) throw std::bad_alloc();
    void* p=std::malloc(n?n:1);
    if(!p) throw std::bad_alloc();
    ++live;
    return p;
}
void operator delete(void* p) noexcept { if(p){--live;std::free(p);} }
void operator delete(void* p,unsigned long) noexcept {::operator delete(p);}
extern "C" void record(int n) {
    trace=10*trace+n+4*std::uncaught_exceptions();
    // By this point only the successfully constructed diagnostic may own a buffer.
    if(live!=baseline+(fail==0)) ++bad_order;
}
int main() {
    const char* text="a message long enough to force external allocation";
    const char* messages[]={"an allocation for the initial prefix: a message long enough to force external allocation",
        text,"a message long enough to force external allocation longer suffix",
        "a prefix longer than the inline capacity: a message long enough to force external allocation",
        "another heap allocated prefix: a message long enough to force external allocation"};
    baseline=live;
    for(int mode=0;mode<5;++mode) {
        int allocations=0;
        for(int step=0;step<=allocations;++step) {
            trace=bad_order=attempts=raw=released=0;
            fail=step;
            try {
                if(mode==4) temporary(text);
                else diagnostic(mode,text);
                return 1;
            } catch(const std::bad_alloc&) {
                if(!step || attempts!=step || raw!=released) return 2;
                if(step==allocations && raw!=1) return 3;
            } catch(const std::exception& e) {
                if(step || std::strcmp(e.what(),messages[mode]) || raw!=1 || released!=0) return 4;
                if(typeid(e)!=(mode==1?typeid(std::invalid_argument):
                              mode==3?typeid(std::logic_error):typeid(std::runtime_error))) return 5;
                allocations=attempts;
                if(allocations<2) return 6;
            }
            fail=0;
            if(trace!=(mode==4?0:65) || bad_order || live!=baseline) return 7;
        }
    }
    if(handled(text)!='a' || live!=baseline) return 8;
    std::string binary("abc\0def",7);
EOF
for t in logic_error domain_error invalid_argument length_error out_of_range \
         runtime_error range_error overflow_error underflow_error; do
    echo "void emit_$t(const std::string& s){throw std::$t(s);}" >>library.cpp
    cat >>host.cpp <<EOF
    static_assert(sizeof(std::$t)==16 && alignof(std::$t)==8);
    extern void emit_$t(const std::string&);
    try {emit_$t(binary); return 9;}
    catch(const std::$t& e) {
        if(typeid(e)!=typeid(std::$t) || std::memcmp(e.what(),binary.data(),binary.size())) return 10;
    }
    if(live!=baseline) return 11;
EOF
done
echo '}' >>host.cpp
"$host" -std=c++23 -O2 -c host.cpp -o host.o
for opt in reference -O0 -O3; do
    if [ "$opt" = reference ]; then
        "$host" -std=c++23 -O2 -fPIC -c library.cpp -o library.o
    else
        "$c" --native-link -fnative-cxx -fgnu-string-abi -std=c++23 "$opt" -c library.cpp -o library.o
    fi
    nm -u library.o | awk '/_ZNSt[0-9]+[a-z_]+(C1ERKNSt7__cxx11|D1Ev)|_ZTISt[0-9]/{print $NF}' | sort >"$opt.nm"
    diff -u reference.nm "./$opt.nm"
    "$host" -shared -Wl,-z,text,--fatal-warnings,--wrap=__cxa_allocate_exception,--wrap=__cxa_free_exception \
        library.o -o libmessage.so
    "$host" -rdynamic host.o -L. -lmessage '-Wl,-rpath,$ORIGIN' -o test
    ./test
done
cat >bad.cpp <<'EOF'
#include <stdexcept>
#include <string>
void bad(const std::string& s) {throw std::runtime_error(s);}
EOF
if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'narrow character message' err
sed 's/const std::string/volatile std::string/' bad.cpp >vol.cpp
if "$c" --native-link -fnative-cxx -fgnu-string-abi -c vol.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'narrow character message' err
echo 'native GNU string exception messages passed'
