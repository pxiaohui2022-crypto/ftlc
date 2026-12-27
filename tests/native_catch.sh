#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > catcher.cpp <<'EOF'
extern "C" void log_cleanup(int);
struct Guard {int id; ~Guard(){log_cleanup(id);}};
int external(int);
int guarded(int n){
    Guard outer{1};
    try { Guard inner{2}; return external(n)+1; }
    catch(const int& x) { Guard caught{3}; return x+2; }
}
int own(int n) {
    try { if (n<0) throw n; return n; }
    catch(int x){return x+1;}
}
int all(int n) {
    try {return external(n);}catch(...){return 42;}
}
int again(int n) {
    try {return external(n);}
    catch (int& x) { ++x; throw x+1; }
}
int rethrow(int n) {
    Guard outer{1};
    try {Guard inner{2}; return external(n);}
    catch (...) {Guard handler{3}; throw;}
}
int modify(int n) {
    try {return external(n);}
    catch(int& x) {x+=2; throw;}
}
int many(int n) {
    int v=0;
    try { v=external(n); } catch(int i) { v=i; }
    try { v=external(-2); } catch(const double& x) { v+=int(x); }
    try { v=external(-3); } catch(...) { ++v; }
    return v;
}
int local(int n) {
    Guard outer{1};
    try { Guard inner{2}; throw n; }
    catch(int x) { return x; }
}
EOF
cat > usecatch.cpp <<'EOF'
#include <exception>
#include <stdexcept>
int guarded(int),own(int),all(int),again(int),many(int),local(int);
int rethrow(int), modify(int);
int dropped;
struct Foreign { ~Foreign(){++dropped;} };
int trace;
extern "C" void log_cleanup(int n){trace=trace*10+n+4*std::uncaught_exceptions();}
int external(int n){if(n==-4)throw Foreign{};if(n==-1)throw 40; if(n==-2)throw 3.25; if(n==-3)throw std::runtime_error("foreign");return 41;}
int main(){
 trace=0;
 if(guarded(1)!=42||trace!=21)return 1;
 trace=0;
 if(guarded(-1)!=42||trace!=631)return 2;
 trace=0;
 try{guarded(-2);return 3;}catch(double v){if(v!=3.25||trace!=65)return 4;}
 trace=0;
 try{guarded(-3);return 5;}catch(const std::runtime_error&){if(trace!=65)return 6;}
 if(own(-5)!=-4||own(5)!=5)return 7;
 if(all(-1)!=42||all(-2)!=42||all(-3)!=42||all(1)!=41)return 8;
 if(all(-4)!=42||dropped!=1)return 9;
 try {again(-1);return 10;}catch(int v){if(v!=42)return 11;}
 if(many(-1)!=44||many(1)!=45)return 12;
 trace=0;
 if(local(42)!=42||trace!=61)return 13;
 trace=0;
 try {rethrow(-4);return 14;}catch(const Foreign&){if(trace!=675||dropped!=1)return 15;}
 if(dropped!=2)return 16;
 try {modify(-1);return 17;}catch(int x){if(x!=42)return 18;}
 if(std::uncaught_exceptions()!=0)return 19;
}
EOF
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx "$opt" -c catcher.cpp -o catcher.o
    nm -u catcher.o | grep -q __cxa_begin_catch
    nm -u catcher.o | grep -q __cxa_end_catch
    nm -u catcher.o | grep -q __cxa_rethrow
    "$host" -shared -Wl,-z,text,--fatal-warnings catcher.o -o libcatcher.so
    "$host" -std=c++20 usecatch.cpp "$opt" -L. -lcatcher '-Wl,-rpath,$ORIGIN' -o run
    ./run
done
for body in 'try {throw 1;} catch(int&&) {}' \
            'try {throw 1;} catch(int*) {}' \
            'try {throw 1;} catch(int) {} catch(...) {}' \
            'try {try {throw 1;} catch (int) {}} catch(...) {}'; do
    echo "void bad() { $body }" >bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'unsupported native catch type|multiple native catch handlers|unsupported nested' err
done
echo 'native C++ catch tests passed'
