#!/bin/sh
# The GNU initial device yields omp_interop_none. Observe the real runtime
# calls as well as their results to check masks, ownership and destruction.
set -eu
ulimit -c 0
c=$(realpath "$1")
cc=${CC:-gcc}
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_TARGET_OFFLOAD=DISABLED OMP_DEFAULT_DEVICE=0 OMP_DYNAMIC=false FTLC_NOCACHE=1
cat >audit.c <<'EOF'
#include <assert.h>
#include <string.h>
#include <omp.h>
static int calls, mapped;
static const void* last_address;
int mapped_at(const void* p) { return p==last_address; }
static void *slots[2];
int events(void) { return calls; }
int mappings(void) { return mapped; }
extern void *__real_omp_get_mapped_ptr(const void *,int);
void *__wrap_omp_get_mapped_ptr(const void* p,int device) {
    last_address=p;
    ++mapped;
    return __real_omp_get_mapped_ptr(p,device);
}
extern void __real_GOMP_interop(int,int,void**,const int*,const char**,int,void**,int,void**,unsigned,void**);
void __wrap_GOMP_interop(int dev,int ni,void **init,const int *type,const char **pref,
                         int nu,void **use,int nd,void **destroy,unsigned flags,void **dep) {
    static const unsigned char order[]={128,1,128,0,128,5,128,0,0};
    assert((!!ni)==(!!init) && (!!ni)==(!!type) && !nu && !use && (!!nd)==(!!destroy));
    assert(!flags && !dep && !(ni && nd) && (ni || nd));
    #ifndef ADDRESS_TEST
    assert(dev==(calls<2 ? -5 : calls<4 ? 2 : calls<6 ? 0 : -5));
    assert(ni+nd==(calls<2 ? 2 : 1));
    if (ni) {
        assert(!(calls&1));
        for (int i=0;i<ni;i++) slots[i]=init[i];
        if (calls==0) assert(type[0]==2 && init[0]!=init[1] && !pref[0]);
        if (calls<6)
            assert(type[ni-1]==1 && pref && pref[ni-1] && !memcmp(pref[ni-1],order,sizeof order));
        else assert(type[0]==2 && !pref);
    } else {
        assert((calls&1) && !pref);
        for(int i=0;i<nd;i++) assert(destroy[i]==slots[i]);
    }
    #endif
    ++calls;
    __real_GOMP_interop(dev,ni,init,type,pref,nu,use,nd,destroy,flags,dep);
}
EOF
cat >args.c <<'EOF'
#include <omp.h>
#include <stdio.h>
#ifdef __cplusplus
extern "C" int events(void) noexcept;
#else
int events(void) __attribute__((__nothrow__));
#endif
int fast(int v,omp_interop_t x,omp_interop_t y){
    printf("fast %d %lu %lu %d\n",v,(unsigned long)x,(unsigned long)y,omp_get_default_device());
    return v+7;
}
#pragma omp declare variant(fast) match(construct={dispatch}) append_args(interop(targetsync),interop(target,prefer_type("cuda",omp_ifr_hip)))
int base(int v){return v;}
void fill(int *p,omp_interop_t x){ *p += (x==omp_interop_none) ? 3 : 9; }
#pragma omp declare variant(fill) match(construct={dispatch}) append_args(interop(targetsync))
void ordinary(int *p){ *p+=2; }
int main(void){
    int start=omp_get_default_device(), k=0;
    omp_interop_t x=omp_interop_none, y=omp_interop_none;
    #pragma omp dispatch
    k=base(1);
    #pragma omp dispatch interop(x) device(2)
    k=base(k);
    #pragma omp dispatch interop(x)
    k=base(k);
    #pragma omp dispatch interop(x,y) device(3)
    k=base(k);
    #pragma omp dispatch novariants(1)
    k=base(k);
    #pragma omp dispatch nocontext(1)
    k=base(k);
    if(events()!=6 || k!=29 || omp_get_default_device()!=start)return 1;
    #pragma omp dispatch
    ordinary(&k);
    return events()!=8 || k!=32;
}
EOF
cp args.c args.cpp
cat >address.cpp <<'EOF'
#include <omp.h>
#include <cstdio>
extern "C" int mappings() noexcept;
int pick(int &v, int *p,omp_interop_t x){return v+*p+(int)x;}
#pragma omp declare variant(pick) match(construct={dispatch}) adjust_args(need_device_addr:v) adjust_args(need_device_ptr:p) append_args(interop(targetsync))
int check(int &v,int *p){return v + *p;}
int &pickref(int& x,omp_interop_t){return x;}
#pragma omp declare variant(pickref) match(construct={dispatch}) append_args(interop(target))
int &ref(int &x){return x;}
int pickdyn(int v,omp_interop_t h){return v+7+(int)h;}
#pragma omp declare variant(pickdyn) match(construct={dispatch},user={condition(v>0)}) append_args(interop(targetsync))
int dyn(int v){return v;}
struct Pair { int first; int second; };
Pair pfast(int v,omp_interop_t){return {v,v+1};}
#pragma omp declare variant(pfast) match(construct={dispatch}) append_args(interop(target))
Pair pair_make(int v){return {v,0};}
int main(){
  int x=7,y=16,*p=&y,z=0,q=0;
  omp_interop_t zero=omp_interop_none;
  #pragma omp dispatch has_device_addr(x) is_device_ptr(p) interop(zero) device(-1)
  z=check(x,p);
  if(mappings()!=0 || z!=23) return 1;
  #pragma omp dispatch interop(zero) device(-1)
  q=check(x,p);
  if(mappings()!=2 || q!=23) return 2;
  #pragma omp dispatch
  q=ref(x);
  if(q!=7) return 3;
  int u=1;
  #pragma omp dispatch
  q=dyn(u++);
  if(q!=8 || u!=2) return 4;
  #pragma omp dispatch
  q=dyn(-2);
  if(q!=-2) return 5;
  Pair value{};
  #pragma omp dispatch
  value=pair_make(12);
  if(value.first!=12 || value.second!=13) return 6;
  return 0;
}
EOF
cat >throw.cpp <<'EOF'
#include <omp.h>
extern "C" int events() noexcept;
int alt(int x,omp_interop_t h){if(x)throw 42;return 0;}
#pragma omp declare variant(alt) match(construct={dispatch}) append_args(interop(targetsync))
int base(int x){return x;}
int main(){
 int v=0;
 try{
   #pragma omp dispatch
   v=base(2);
 }catch(int x){ v=x; }
 return v!=42 || events()!=2;
}
EOF
# FTLC unwinding stress test. A throwing actual is shared by all
# candidate call expressions. Only the chosen arm owns any slots.
cat >operand.cpp <<'EOF'
#include <omp.h>
#include <cstdio>
extern "C" int events() noexcept;
int positive(int p,int x,omp_interop_t h){return p+x;}
int negative(int p,int x,omp_interop_t h,omp_interop_t j){return p-x;}
#pragma omp declare variant(positive) match(construct={dispatch},user={condition(p>0)}) append_args(interop(targetsync))
#pragma omp declare variant(negative) match(construct={dispatch},user={condition(p<0)}) append_args(interop(target),interop(targetsync))
int base(int p,int x){return p;}
int make(int x){if(x)throw x;return 0;}
int test(int p) {
 int v=0;
 try{
   #pragma omp dispatch
   v=base(p,make(12));
 }catch(int x){ v=x; }
 std::printf("p=%d v=%d calls=%d\n",p,v,events());
 return v!=12;
}
int main(){ return test(0)||events()!=0||test(-1)||events()!=2||test(1)||events()!=4; }
EOF
cat >ranges.cpp <<'EOF'
#include <omp.h>
#include <cstdio>
extern "C" int mappings() noexcept;
extern "C" int mapped_at(const void*) noexcept;
int pick(int &x){return x+11;}
#pragma omp declare variant(pick) match(construct={dispatch}) adjust_args(need_device_addr:x)
int get(int &x){return x;}
struct X { int key; int a[4]; };
int main(){
 int a[8]={2,3,5,7,11,13,17,19}, row[2][2]={{3,4},{5,6}},*p=a;
 int i=2,k=0,lo=1,n=3;
 #pragma omp dispatch has_device_addr(a)
 k=get(a[i++]);
 if(k!=16||i!=3||mappings()!=0)return 1;
 #pragma omp dispatch has_device_addr(p[lo++:n++])
 k=get(p[i++]);
 if(k!=18||i!=4||lo!=2||n!=4||mappings()!=0)return 2;
 #pragma omp dispatch has_device_addr(a[1:3])
 k=get(a[i++]);
 if(k!=22||i!=5||mappings()!=1||!mapped_at(&a[4]))return 3;
 #pragma omp dispatch has_device_addr(row[0:2][:])
 k=get(row[1][0]);
 if(k!=16||mappings()!=1)return 4;
 X x={41,{1,2,3,4}};
 #pragma omp dispatch has_device_addr(x.a[1:3],x.key)
 k=get(x.a[2]);
 if(k!=14||mappings()!=1)return 5;
 #pragma omp dispatch has_device_addr(x.a[1:3],x.key)
 k=get(x.key);
 if(k!=52||mappings()!=1)return 6;
 #pragma omp dispatch has_device_addr(x.a[1:3],x.key)
 k=get(x.a[0]);
 if(k!=12||mappings()!=2||!mapped_at(&x.a[0]))return 7;
 return 0;
}
EOF
cat >pointer.cpp <<'EOF'
#include <omp.h>
#include <cstdio>
extern "C" int mappings() noexcept;
int chosen(int*& p){return *p;}
#pragma omp declare variant(chosen) match(construct={dispatch}) adjust_args(need_device_ptr:p)
int take(int *&p){return -1;}
int main(){
 int x=7,*p=&x,k;
 #pragma omp dispatch is_device_ptr(p)
 k=take(p);
 if(k!=7||mappings()!=0)return 1;
 #pragma omp dispatch
 k=take(p);
 if(k!=7||mappings()!=1)return 2;
 return 0;
}
EOF
cat >var.c <<'EOF'
#include <omp.h>
int extra(int n,omp_interop_t obj,...);
#pragma omp declare variant(extra) match(construct={dispatch}) append_args(interop(targetsync))
int common(int n,...);
int main(void) {
    int k=0;
    #pragma omp dispatch
    k=common(2,13,3.0);
    return k!=18;
}
EOF
cat >host.c <<'EOF'
#include <omp.h>
#include <stdarg.h>
int extra(int n,omp_interop_t obj,...) {
    va_list ap; va_start(ap,obj); int r=va_arg(ap,int); double x=va_arg(ap,double); va_end(ap);
    return n+r+(int)x+100*(obj!=omp_interop_none);
}
int common(int n,...) { return -1; }
EOF

"$cc" -std=c17 -c audit.c -o audit.o
"$cc" -std=c17 -DADDRESS_TEST -c audit.c -o trace.o
"$cc" -std=c17 -c host.c -o host.o
wrap="-Wl,--wrap=GOMP_interop -Wl,--wrap=omp_get_mapped_ptr"
for opt in -O0 -O3; do
    for ext in c cpp; do
        case $ext in
            c) host="$cc"; std=c17 ;;
            cpp) host="$cxx"; std=c++20 ;;
        esac
        "$host" -std="$std" -fopenmp "$opt" args."$ext" audit.o $wrap -o control
        "$c" -std="$std" -fopenmp "$opt" args."$ext" audit.o $wrap -o run
        nm -D run | grep -q GOMP_interop
        ./control >reference
        ./run >actual
        cmp reference actual
    done
    # Extra parameters must precede variadic arguments in the native ABI.
    for compiler in "$cc" "$c"; do
        "$compiler" -std=c17 -fopenmp "$opt" var.c host.o -o variadic
        ./variadic
    done
    # GNU 16 does not yet parse need_device_addr. Count actual runtime
    # lookups with and without the dispatch address and pointer clauses.
    for file in address ranges throw operand pointer; do
        "$c" -std=c++20 -fopenmp "$opt" "$file.cpp" trace.o $wrap -o call
        ./call
    done
done

bad() {
    printf '%b\n' '#include <omp.h>' "$1" >bad."$ext"
    rc=0
    "$c" -fopenmp -c bad."$ext" -o bad.o >err 2>&1 || rc=$?
    test "$rc" = 1 && grep -Eq "$2" err || { cat bad."$ext" err; exit 1; }
}
for ext in c cpp; do
    one='int pick(int,omp_interop_t);\n#pragma omp declare variant(pick) match(construct={dispatch}) append_args(interop(target))\nint base(int a);\n'
    bad 'int pick(int,omp_interop_t);\n#pragma omp declare variant(pick) match(construct={parallel}) append_args(interop(target))\nint base(int a);' 'requires a dispatch'
    bad 'int pick(int,int);\n#pragma omp declare variant(pick) match(construct={dispatch}) append_args(interop(target))\nint base(int a);' 'incompatible OpenMP'
    bad 'int pick(int,omp_interop_t);\n#pragma omp declare variant(pick) match(construct={dispatch}) append_args(interop(target)) append_args(interop(targetsync))\nint base(int a);' 'duplicate OpenMP append_args'
    bad 'int pick(int,omp_interop_t);\n#pragma omp declare variant(pick) match(construct={dispatch}) append_args(interop(target,target))\nint base(int a);' 'distinct OpenMP interop'
    bad 'int pick(int);\n#pragma omp declare variant(pick) match(construct={dispatch}) adjust_args(need_device_addr:a)\nint base(int a);' 'requires a reference|invalid OpenMP argument'
    bad 'int base(int); void run(omp_interop_t x){\n#pragma omp dispatch interop(x)\nbase(1);}' 'matching variant'
    bad "${one}"'void run(omp_interop_t x,omp_interop_t y){\n#pragma omp dispatch interop(x,y)\nbase(1);}' 'require a device'
    bad "${one}"'void run(omp_interop_t x,omp_interop_t y){\n#pragma omp dispatch device(1) interop(x,y)\nbase(1);}' 'too many OpenMP'
    bad "${one}"'void run(omp_interop_t x){\n#pragma omp dispatch interop(x) interop(x)\nbase(1);}' 'duplicate OpenMP dispatch'
    bad "${one}"'void run(int x){\n#pragma omp dispatch interop(x) device(1)\nbase(1);}' 'expected omp_interop_t'
    bad "${one}"'void run(int* x){\n#pragma omp dispatch has_device_addr(x) is_device_ptr(x)\nbase(1);}' 'duplicate OpenMP dispatch'
    bad "${one}"'void run(int* x){\n#pragma omp dispatch has_device_addr(x[:])\nbase(1);}' 'pointer section requires a length'
    bad "${one}"'void run(int* x){\n#pragma omp dispatch has_device_addr(x[1:2:3])\nbase(1);}' 'stride requires target update'
done
