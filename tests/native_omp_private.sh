#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_DYNAMIC=false OMP_THREAD_LIMIT=4
cat > plain.cpp <<'EOF'
#include <omp.h>
int main(){
 int a[2][3]={{1,2,3},{4,5,6}}, b=8; int& r=b;
 int out[4]={};
 #pragma omp parallel num_threads(4) firstprivate(a,r)
 {
   out[omp_get_thread_num()]=++a[1][0]+ ++r;
 }
 for(int i=0;i<4;++i)if(out[i]!=14)return 1;
 if(a[1][0]!=4||b!=8)return 2;
 #pragma omp parallel for num_threads(4) firstprivate(a,r) lastprivate(a,r)
 for(int j=0;j<12;++j){a[0][0]=j; r=5*j;}
 if(a[0][0]!=11||b!=55)return 3;
}
EOF
cat > object.cpp <<'EOF'
#include <omp.h>
int copies, dtors, assigns;
struct X {
    int x;
    X():x(3){}
    X(const X& a):x(a.x) { __atomic_fetch_add(&copies,1,0); }
    X& operator=(const X& a) { x=a.x; __atomic_fetch_add(&assigns,1,0); return *this; }
    ~X(){__atomic_fetch_add(&dtors,1,0);}
};
int main(){
 X a[2][3]; X b; X& c=b; int out[4]={};
 #pragma omp parallel num_threads(4) firstprivate(a,c)
 {
    int i=omp_get_thread_num();
    ++a[1][1].x; ++c.x;
    out[i]=a[1][1].x+c.x;
 }
 if(copies!=28||dtors!=28||assigns!=0)return 1;
 if(a[1][1].x!=3||b.x!=3)return 2;
 for(int i=0;i<4;++i) if(out[i]!=8)return 3;
 #pragma omp parallel for num_threads(4) firstprivate(a,c) lastprivate(a,c)
 for(int j=0;j<32;++j) {a[0][0].x=j; c.x=j*2;}
 if(a[0][0].x!=31||b.x!=62)return 4;
 if(copies!=56||dtors!=56||assigns!=7)return 5;
 #pragma omp parallel num_threads(4)
 {
   X d[2];
   #pragma omp single copyprivate(d)
   { d[0].x=42; d[1].x=1; }
   out[omp_get_thread_num()]=d[0].x+d[1].x;
 }
 for(int i=0;i<4;++i) if(out[i]!=43) return 6;
 if(assigns!=13||dtors!=64)return 7;
}
EOF
cat > safety.cpp <<'EOF'
#include <omp.h>
int main(){
 int a[8]={},n=8,c=1;
 #pragma omp parallel for firstprivate(n,c) default(none) shared(a) schedule(dynamic,c)
 for(int i=0;i<n;++i) a[i]=i;
 for(int i=0;i<n;++i) if(a[i]!=i)return 1;
 int b[4]={}, first=2;
 #pragma omp parallel default(private) shared(b) firstprivate(first)
 { b[omp_get_thread_num()]=++first; }
 for(int i=0;i<4;++i) if(b[i]!=3)return 2;
 int s=0;
 #pragma omp parallel for default(none) shared(n) reduction(+:s)
 for(int i=0;i<n;++i) s+=i;
 return s!=28;
}
EOF
cat > singler.cpp <<'EOF'
#include <omp.h>
int main(){
 int a[12]={},x=3;
 int&r=x;
 #pragma omp parallel num_threads(4)
 {
    int y=0;
    int& z=y;
    #pragma omp single copyprivate(z)
    { z=42; }
    a[omp_get_thread_num()]=z;
    #pragma omp single firstprivate(r)
    { a[4]=++r; }
 }
 for(int i=0;i<4;++i) if(a[i]!=42) return 1;
 return a[4]!=4 || r!=3;
}
EOF
cat > multi.cpp <<'EOF'
#include <omp.h>
int states[4]={}, ctor=0, dtor=0, assign=0;
struct Box{
 int n;
 Box():n(3){}
 Box(const Box& x):n(x.n){__atomic_fetch_add(&ctor,1,0);}
 Box& operator=(const Box& x){n=x.n;__atomic_fetch_add(&assign,1,0);return *this;}
 ~Box(){__atomic_fetch_add(&dtor,1,0);}
};
int main(){
 Box a[3];
 #pragma omp parallel num_threads(4) shared(a)
 {
  #pragma omp for firstprivate(a) lastprivate(a)
  for(int i=0;i<4;++i) {
    states[i]=++a[0].n;
    a[1].n=i;
  }
  #pragma omp sections firstprivate(a) lastprivate(a)
  {
   #pragma omp section
   {a[1].n=4;}
   #pragma omp section
   {a[1].n=7;}
  }
 }
 if(a[1].n!=7 || ctor!=24 || dtor!=24 || assign!=6) return 1;
 for (int i=0;i<4;++i) if(states[i]!=4)return 2;
}
EOF
cat > members.cpp <<'EOF'
struct Sum {
 int a[32], x;
 void go(){
   #pragma omp parallel num_threads(4)
   #pragma omp single
   {
    for(int i=0;i<32;++i) {
      #pragma omp task firstprivate(x)
      {a[i]=i+x;}
    }
    ++x;
   }
 }
};
int main(){
 Sum s{{},3};
 s.go();
 for(int i=0;i<32;++i)if(s.a[i]!=i+3)return 1;
}
EOF
cat > membersarr.cpp <<'EOF'
#include <omp.h>
struct A {
 int e[2], a[4];
 void f(){
  #pragma omp parallel num_threads(4) default(none) shared(a) firstprivate(e)
  {a[omp_get_thread_num()]=++e[1];}
 }
 void task(){
  #pragma omp parallel
  #pragma omp single
  {
   #pragma omp task firstprivate(e) shared(a)
   { a[0]=++e[1]; }
  }
 }
};
int main(){
 A x{{2,3},{}};
 x.f();if(x.e[1]!=3)return 1;
 for(int i=0;i<4;++i) if(x.a[i]!=4)return 2;
 x.a[0]=0;
 x.task();if(x.a[0]!=4||x.e[1]!=3)return 3;
}
EOF
cat > copydef.cpp <<'EOF'
#include <omp.h>
int main(){
 int v=1,a[4]={};
 #pragma omp parallel default(firstprivate) shared(a)
 {
  ++v;
  #pragma omp single copyprivate(v)
  { v=9; }
  a[omp_get_thread_num()]=v;
 }
 for(int j=0;j<4;++j)if(a[j]!=9)return 1;
}
EOF
cat > broadcast.cpp <<'EOF'
#include <omp.h>
struct Box { int x=1; void* operator&() { return nullptr; } };
int main(){
 int fail[4]={};
 Box b;
 #pragma omp parallel num_threads(4) firstprivate(b) shared(fail)
 {
   int i=omp_get_thread_num();
   int a[3]={};
   for(int j=0;j<50;++j){
    #pragma omp single copyprivate(b,a)
    { b.x=5+j; a[0]=j; a[1]=j+1; a[2]=j+2; }
    if(b.x!=5+j || a[0]!=j || a[1]!=j+1 || a[2]!=j+2) fail[i]=1;
   }
 }
 if(b.x!=1)return 1;
 #pragma omp parallel for firstprivate(b) lastprivate(b)
 for(int k=0;k<18;++k) b.x=k;
 if(b.x!=17)return 3;
 for(int i=0;i<4;++i)if(fail[i])return 2;
}
EOF
cat > orphan.cpp <<'EOF'
int global;
void orphan(int& ref){
 #pragma omp for firstprivate(ref) lastprivate(ref)
 for(int i=0;i<32;++i)ref=i;
}
int main(){
 int v=0;
 #pragma omp parallel num_threads(4) shared(v)
 {
  orphan(v);
  int& r = global;
  #pragma omp for firstprivate(r) lastprivate(r)
  for(int i=0;i<32;++i)r=i+1;
 }
 return global!=32 || v!=31;
}
EOF
for src in plain object safety singler multi members membersarr copydef broadcast orphan; do
    for opt in -O0 -O3; do
        "${CXX:-g++}" -std=c++23 -fopenmp "$opt" "$src.cpp" -o reference
        "$c" --native-link -fopenmp -std=c++23 "$opt" "$src.cpp" -o run
        timeout 10 ./reference
        timeout 10 ./run
    done
done

# The loop header belongs to the worker, including schedule expressions.
# A subconstruct's data clauses also reference the enclosing environment.
for code in \
    '@ parallel for default(none) shared(a) # for(int i=0;i<n;++i) a[i]=i;' \
    '@ parallel for default(none) shared(a) # for(int i=n;i<8;++i) a[i]=i;' \
    '@ parallel for default(none) shared(a) # for(int i=0;i<8;i+=n) a[i]=i;' \
    '@ parallel for default(none) shared(a) schedule(dynamic,n) # for(int i=0;i<8;++i) a[i]=i;' \
    '@ parallel default(none) shared(a) # {a[0]=r;}' \
    '@ parallel default(none) # { @ task shared(n) # { ++n; } }' \
    '@ parallel # { @ single copyprivate(n) # { n=7; } }' \
    '@ parallel # { @ single copyprivate(a) # { a[0]=7; } }' \
    '@ parallel firstprivate(n) # { @ single firstprivate(n) # { ++n; } }' \
    '@ parallel private(n) # { @ for lastprivate(n) # for(int i=0;i<8;++i) n=i; }' \
    '@ parallel default(none) # { @ parallel shared(n) # {} }' \
    '@ parallel default(none) # { @ task shared(g) # {} }' \
    '@ parallel default(none) # { @ task firstprivate(g) # {} }' \
    '@ task private(t) # {}' \
    '@ parallel shared(g) # { int& alias=g; @ single copyprivate(alias) # {alias=42;} }' \
    '@ parallel copyin(n) # { ++n; }'; do
    printf 'int g; thread_local int t; void f(int n){ int a[8]={}; const int r=n;\n%s\n}\n' "$code" | sed 's/#/\n/g;s/@/\n#pragma omp/g' >bad.cpp
    if "${CXX:-g++}" -std=c++23 -fopenmp -c bad.cpp -o bad.o 2>gcc.err; then exit 1; fi
    if "$c" --native-object -fopenmp -std=c++23 bad.cpp -o bad.o 2>err; then exit 1; fi
    grep -Eq 'OpenMP|not captured' err
done
echo 'native OpenMP data environment tests passed'
