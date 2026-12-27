#!/bin/sh
set -eu
c=$(realpath "$1")
host=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
cat > library.cpp <<'EOF'
int checked(int n) { if (n<0) throw n; return n; }
int host_throw(int);
int pass(int x) { return host_throw(x)+1; }
EOF
cat > main.cpp <<'EOF'
#include <initializer_list>
int checked(int);
int pass(int);
int host_throw(int x) { if (x<0) throw x; return x; }
static int cleanups;
struct Guard { ~Guard() { ++cleanups; } };
template<class T> void check(void (*f)(T), T value) {
    int before=cleanups;
    try { Guard g; f(value); }
    catch (const T& x) {
        if (value==x && cleanups==before+1) return;
    }
    __builtin_trap();
}
int main() {
    if (checked(2)!=2 || pass(2)!=3) return 1;
    for (auto f : {&checked, &pass}) {
        try { f(-7); return 2; }
        catch (int x) { if (x!=-7) return 3; }
    }
EOF
for type in bool char 'signed char' 'unsigned char' short 'unsigned short' int 'unsigned int' \
            long 'unsigned long' 'long long' 'unsigned long long' float double; do
    id=$(echo "$type" | tr ' ' _)
    echo "void emit_$id($type x) { throw x; }" >>library.cpp
    echo "    extern void emit_$id($type);" >>main.cpp
    echo "    check(emit_$id, static_cast<$type>(-7));" >>main.cpp
done
echo '}' >>main.cpp
for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx "$opt" -c library.cpp -o library.o
    readelf -SW library.o | grep -q '\.rela.eh_frame'
    nm -u library.o | grep -q '__cxa_throw'
    "$host" -shared -Wl,-z,text library.o -o libthrow.so
    "$host" -std=c++20 "$opt" main.cpp -L. -lthrow '-Wl,-rpath,$ORIGIN' -o run
    ./run
done
cat > cleanup.cpp <<'EOF'
extern "C" void log_cleanup(int);
struct A { int id; ~A(){log_cleanup(id);} };
int run(int x){ A one{1}; if(x==1) throw 11; A two{2}; if(x==2) throw 22; return 33; }
EOF
cat > main.cpp <<'EOF'
#include <exception>
int run(int);
int trace;
extern "C" void log_cleanup(int x) { trace=trace*10+x+4*std::uncaught_exceptions(); }
int main() {
 trace=0;
 if (run(3)!=33||trace!=21) return 1;
 trace=0;
 try {run(1);return 2;}catch(int x){if(x!=11||trace!=5)return 3;}
 trace=0;
 try {run(2);return 4;}catch(int x){if(x!=22||trace!=65)return 5;}
}
EOF

for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx "$opt" -c cleanup.cpp -o cleanup.o
    nm -u cleanup.o | grep -q '_Unwind_Resume'
    "$host" -shared -Wl,-z,text,--fatal-warnings cleanup.o -o libtrace.so
    "$host" -std=c++20 main.cpp "$opt" -L. -ltrace '-Wl,-rpath,$ORIGIN' -o trace
    ./trace
done
# Unwind from host and FTLC callees through live local objects.
cat > varied.cpp <<'EOF'
extern "C" void log_cleanup(int);
struct A { int id; ~A(){ log_cleanup(id); } };
void host_void(int);
double host_float(int);
long host_stack(long,long,long,long,long,long,long,long);
int local_throw(int n) { A a{2}; if (n<0) throw n; return n; }
int local(int n) { A b{1}; return local_throw(n)+1; }
void v(int n) { A b{1}; host_void(n); }
double d(int n) { A b{1}; return host_float(n)+1.; }
long s(int n) { A b{1}; return 1+host_stack(1,2,3,4,5,6,7,n); }
int cb(int(*f)(int),int n) { A b{1}; return 1+f(n); }
int nested(int n) { A b{1}; if(n<0) throw local_throw(n); return 42; }
EOF
cat > variedmain.cpp <<'EOF'
#include <exception>
int local(int),cb(int(*)(int),int),nested(int);
long s(int);
void v(int);
double d(int);
int trace;
extern "C" void log_cleanup(int x) { trace=trace*10+x+4*std::uncaught_exceptions(); }
void host_void(int n){if(n<0) throw n;}
double host_float(int n){host_void(n);return 17.5;}
long host_stack(long a,long b,long c,long d,long e,long f,long g,long h){host_void(int(h));return a+b+c+d+e+f+g+h;}
int host_int(int n){host_void(n);return n;}
int indirect(int n){return cb(host_int,n);}
int main(){
 trace=0;
 if(local(1)!=2 || trace!=21)return 1;
 trace=0;
 if(d(1)!=18.5 || trace!=1)return 2;
 trace=0;
 if(s(1)!=30||trace!=1)return 3;
 trace=0;
 v(2);
 if(trace!=1)return 4;
 trace=0;
 if(indirect(1)!=2||trace!=1)return 5;
 for(int i=0;i<6;++i){
   trace=0;
   try{
      if(i==0)local(-7);
      if(i==1)d(-7);
      if(i==2)s(-7);
      if(i==3)v(-7);
      if(i==4)indirect(-7);
      if(i==5)nested(-7);
      return 100+i;
   }catch(int x){
      if(x!=-7||trace!=((i==0||i==5)?65:5))return 10+i;
   }
 }
}
EOF

for opt in -O0 -O3; do
    "$c" --native-link -fnative-cxx "$opt" -c varied.cpp -o varied.o
    "$host" -shared -Wl,-z,text,--fatal-warnings varied.o -o libvaried.so
    "$host" -std=c++20 variedmain.cpp "$opt" -L. -lvaried '-Wl,-rpath,$ORIGIN' -o varied
    ./varied
done
for body in 'throw;' 'struct S { int x; }; throw S{4};' 'try {throw 1;} catch(int) {}'; do
    echo "void bad() { $body }" >bad.cpp
    if "$c" --native-link -fnative-cxx -c bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'unsupported exception type|native exception handler' err
done
echo 'native C++ exception tests passed'
