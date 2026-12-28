#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_NUM_THREADS=4 OMP_DYNAMIC=false OMP_THREAD_LIMIT=4
# Block the issuing thread outside the runtime until a different thread
# has started the child. The timeout also catches synchronous stand-ins.
cat > life.cpp <<'EOF'
extern "C" int omp_in_final() noexcept;
extern "C" int omp_get_thread_num() noexcept;
extern "C" double omp_get_wtime() noexcept;
int g = 5;
void orphan(int& x,int v) {
    #pragma omp task shared(x)
    { x=v; }
}
int main(){
 int a[128] = {}, done = 0, check = 0, ack = 0, issuer = -1, receiver = -1;
 int b[3] = {2, 3, 5}, q = 9, snapshot = 0;
 int& ref = q;
 #pragma omp parallel num_threads(4)
 {
 #pragma omp single
 {
    issuer = omp_get_thread_num();
    #pragma omp task shared(ack, receiver, check)
    {
        receiver = omp_get_thread_num();
        __atomic_store_n(&ack, 1, 3);
        double until = omp_get_wtime() + 2.0;
        while (__atomic_load_n(&ack, 2) != 2 && omp_get_wtime() < until) {}
        if (__atomic_load_n(&ack,2) == 2) check = 1;
    }
    double until = omp_get_wtime() + 2.0;
    while (__atomic_load_n(&ack,2) == 0 && omp_get_wtime() < until) {}
    __atomic_store_n(&ack, 2, 3);
    #pragma omp taskwait
    #pragma omp task firstprivate(ref,b,g) shared(snapshot) default(none)
    { snapshot = ++ref + ++b[1] + ++g; }
    #pragma omp taskwait
    #pragma omp taskgroup
    {
        for(int j=0;j<128;++j) {
           int k = 1;
           #pragma omp task private(k) depend(out:a[j:1])
           { k = j+1; a[j] = k; }
           #pragma omp task depend(inout:a[j])
           { a[j] += 2; }
        }
        #pragma omp taskwait depend(in:a[1])
        done = a[1];
    }
    #pragma omp task if(task:0) final(true) shared(done)
    {
        if (omp_in_final()) ++done;
        #pragma omp task shared(done)
        { if (omp_in_final()) ++done; }
        ++done;
    }
    #pragma omp taskgroup
    { orphan(a[127],1024); }
 }
 }
 if (receiver==issuer || check != 1) return 1;
 if (snapshot != 20 || q != 9 || b[1] != 3 || g != 5) return 2;
 if (done != 7) return 3;
 for(int i=0;i<127;++i) if (a[i]!=i+3) return 4;
 if (a[127] != 1024) return 5;
}
EOF
cat > env.cpp <<'EOF'
struct P { int m; int n; };
int main(){
 int a[12] = {}, val = 3, b = 5;
 #pragma omp parallel
 {
  #pragma omp single
  {
    int x = 11, k = 0;
    P p {3, 8};
    int &z = x;
    #pragma omp task default(firstprivate) shared(a)
    { a[0]=++x; a[1]=++val; a[2] = ++p.n; a[3] = ++z; }
    #pragma omp task default(shared)
    { k = 7; ++b; }
    #pragma omp taskwait
    a[4] = k;
    a[5] = p.n;
    a[6] = x;
    #pragma omp task firstprivate(val)
    {
      ++val;
      #pragma omp task
      { a[7] = ++val; }
      #pragma omp taskwait
      a[8]=val;
    }
    #pragma omp taskwait
    a[9]=val;
  }
 }
 int want[10]={12,4,9,12,7,8,11,5,4,3};
 for(int i=0;i<10;++i) if(a[i]!=want[i]) return i+1;
 if(b!=6) return 11;
}
EOF
cat > loops.cpp <<'EOF'
int main() {
    long long a[100] = {}, b[31] = {};
    int n = 101, extra = 3;
    #pragma omp parallel
    {
      #pragma omp single
      {
        #pragma omp taskloop grainsize(strict:3) default(none) shared(a) firstprivate(extra) if(taskloop:0)
        for (int i=-7; i<n-8; i+=2) {
            a[i+7]=extra++;
        }
        #pragma omp taskloop num_tasks(strict:4) nogroup
        for (long i=90;i>=0;i-=3) {
            b[i/3]=i;
        }
        #pragma omp taskwait
        #pragma omp taskloop
        for (int i=0; i<0; ++i) b[i]=9;
      }
    }
    for (int i=0;i<100;++i) if (a[i] != (i%2 ? 0 : 3+i/2%3)) return 1;
    for (int i=0;i<31;++i) if (b[i] != 3*i) return 2;
    if (extra != 3) return 3;
}
EOF
cat > abi.cpp <<'EOF'
int main(){
 int a[128]={};
 int done=0;
 #pragma omp parallel num_threads(4)
 {
 #pragma omp single
 {
   #pragma omp taskgroup
   {
     for(int i=0;i<128;++i){
       #pragma omp task firstprivate(i) shared(a) depend(out:a[i]) if(i!=17) final(i==9) priority(i) untied mergeable
       { a[i]=2*i; }
       #pragma omp task depend(inout:a[i]) shared(a)
       { ++a[i]; }
     }
     #pragma omp taskwait depend(in:a[4])
     #pragma omp taskyield
   }
   #pragma omp taskloop grainsize(strict:5) firstprivate(done) shared(a)
   for(int i=0;i<128;++i) a[i]+=done+1;
   #pragma omp taskwait
 }
 }
 for(int i=0;i<128;++i)if(a[i]!=2*i+2)return i+1;
}
EOF
cat > private.cpp <<'EOF'
int main() {
    int a = 1, b[4] = {}, c = 0;
    #pragma omp task default(private) shared(c)
    {
       a = 4;
       b[2] = a + 3;
       #pragma omp task shared(c)
       { c = b[2] + a; }
       #pragma omp taskwait
    }
    #pragma omp taskwait
    return !(a == 1 && b[2] == 0 && c == 11);
}
EOF
cat > extended.cpp <<'EOF'
int main() {
    int p[2]={}, a[12]={}, b[12]={}, total=0, snapshot=0;
    #pragma omp parallel
    {
        #pragma omp single
        {
            #pragma omp task depend(out:p[:1]) depend(out:p[1])
            { p[0]=1; p[1]=2; }
            for(int k=0;k<12;++k) {
                #pragma omp task depend(inoutset:p[0]) depend(in:p[1])
                { a[k]=p[0]+p[1]+k; }
                #pragma omp task depend(mutexinoutset:total)
                { total+=k; }
            }
            #pragma omp taskwait depend(in:p[0]) nowait
            #pragma omp task depend(out:p[0])
            { for (int j=0; j<12; ++j) b[j]=a[j]; }
            #pragma omp task depend(out:omp_all_memory)
            { snapshot=total; }
            #pragma omp taskwait
        }
    }
    if (snapshot!=66) return 1;
    for (int i=0; i<12; ++i) if (b[i]!=i+3) return 2;
}
EOF
cat > counters.cpp <<'EOF'
struct Trace {
 int v;
 int* state;
 Trace(int* s) :v(7), state(s) {}
 Trace(const Trace& a):v(a.v),state(a.state) { __atomic_fetch_add(state,1,0); }
 ~Trace() { __atomic_fetch_add(state,100,0); }
};
int main() {
 int state = 0, a[64]={}, x=0, y=0;
 #pragma omp parallel num_threads(4)
 {
  #pragma omp single
  {
   {
    Trace t(&state);
    #pragma omp task firstprivate(t) shared(x)
    { x = ++t.v; }
    #pragma omp task if(0)
    { y = --t.v; }
    #pragma omp taskloop num_tasks(strict:4) nogroup
    for(int i=0;i<64;++i) a[i] = ++t.v;
   }
   #pragma omp taskwait
  }
 }
 if(state!=706) return 1;
 if(x!=8 || y!=6) return 2;
 for(int i=0;i<64;++i) if(a[i]!=i%16+8) return 3;
}
EOF
cat > parallel.cpp <<'EOF'
extern "C" int omp_get_thread_num() noexcept;
struct T {
 int v;
 int* state;
 T(int* s) :v(7), state(s) {}
 T(const T& a):v(a.v),state(a.state) { __atomic_fetch_add(state,1,0); }
 ~T() { __atomic_fetch_add(state,100,0); }
};
int main(){
  int state = 0, a[4]={}, b[4]={}, x = 1;
  {
   T t(&state);
   #pragma omp parallel num_threads(4) default(firstprivate) shared(a)
   {
     int j=omp_get_thread_num();
     ++t.v;
     #pragma omp task
     { a[j] = ++t.v; }
   }
   if (t.v!=7 || state!=808) return 1;
  }
  #pragma omp parallel num_threads(4) default(private) shared(b)
  {
     int j=omp_get_thread_num();
     x=j+5;
     #pragma omp task
     { b[j] = ++x; }
  }
  if (state != 908||x!=1) return 2;
  for(int i=0;i<4;++i)if(a[i]!=9||b[i]!=i+6)return 3;
}
EOF
cat > tr.cpp <<'EOF'
int main(){
 long long total=1; int last=0;
 #pragma omp parallel
 {
 #pragma omp single
 {
   #pragma omp taskgroup task_reduction(+:total)
   {
    for(int i=1;i<=64;++i) {
     #pragma omp task in_reduction(+:total)
     { total+=i; }
    }
   }
   #pragma omp taskloop collapse(2) reduction(+:total) lastprivate(last)
   for(int x=0;x<4;++x) for(int i=1;i<=16;++i) { total+=i; last=x*100+i; }
 }
 }
 return total!=2625 || last!=316;
}
EOF
cat > tr2.cpp <<'EOF'
int main(){
 int a=1,b=1,c=3;
 #pragma omp parallel
 {
 #pragma omp single
 {
   #pragma omp taskgroup task_reduction(+:a,b) task_reduction(*:c)
   {
     for(int i=0;i<4;++i){
       #pragma omp task in_reduction(+:a,b) in_reduction(*:c)
       { ++a; b+=i;c*=2; }
     }
   }
 }
 }
 return a!=5||b!=7||c!=48;
}
EOF
cat > nestred.cpp <<'EOF'
int main() {
 int sum=1;
 #pragma omp parallel
 {
  #pragma omp single
  {
   #pragma omp taskgroup task_reduction(+:sum)
   {
    for (int i=0;i<10;++i) {
      #pragma omp task in_reduction(+:sum)
      {
        sum+=i;
        #pragma omp task in_reduction(+:sum)
        { sum+=2*i; }
      }
    }
   }
  }
 }
 return sum!=136;
}
EOF
cat > redplus.cpp <<'EOF'
int main() {
    int low=100, high=-5, final=3, i=0, last=0;
    unsigned bits=0, mask=255, sum=2;
    long long empty=5, tri=0;
    #pragma omp parallel
    {
        #pragma omp single
        {
            #pragma omp taskgroup task_reduction(+:sum) task_reduction(min:low) task_reduction(max:high) task_reduction(|:bits) task_reduction(&:mask)
            {
                #pragma omp taskloop nogroup in_reduction(+:sum) in_reduction(min:low) in_reduction(max:high) in_reduction(|:bits) in_reduction(&:mask)
                for (int j=-3;j<19;++j) {
                    sum += j+3;
                    if (j<low) low=j;
                    if (j>high) high=j;
                    bits |= 1u<<((j+3)%6);
                    mask &= ~(1u<<((j+3)%6));
                }
            }
            #pragma omp taskloop reduction(+:empty)
            for (int j=0;j<0;++j) ++empty;
            #pragma omp taskloop collapse(2) reduction(+:tri)
            for (int r=0;r<20;++r) for (int c=0;c<=r;++c) tri += c;
            #pragma omp taskloop lastprivate(i,last,final) firstprivate(final)
            for (i=2; i<=17; i+=3) {
                last=i;
                final=i+2;
            }
        }
    }
    if (low != -3 || high != 18 || bits != 63 || mask!=192 || sum != 233) return 1;
    if (i != 20 || last != 17 || final != 19 || empty!=5) return 2;
    if (tri != 1330) return 3;
}
EOF
cat > privateobj.cpp <<'EOF'
extern "C" int omp_get_thread_num() noexcept;
int state=0;
struct X {
    int v;
    X():v(3){ __atomic_fetch_add(&state,1,0); }
    ~X(){ __atomic_fetch_add(&state,100,0); }
};
int main(){
    int a[4]={}, b[4]={};
    {
        X x, y[2];
        #pragma omp parallel default(private) shared(a,b) num_threads(4)
        {
            int i=omp_get_thread_num();
            a[i]=++x.v;
            #pragma omp task default(private) shared(b) firstprivate(i)
            { b[i]=y[0].v + ++y[1].v; }
        }
        if(x.v!=3 || y[0].v!=3 || y[1].v!=3) return 1;
    }
    if (state!=1515) return 2;
    for(int i=0;i<4;++i)if (a[i]!=4||b[i]!=7) return 3;
}
EOF
cat > dte.cpp <<'EOF'
#include <omp.h>
struct Part {
 int v;
 Part():v(42){}
 Part(const Part& p):v(p.v){}
 ~Part(){}
};
int main() {
    int value=0, other=0;
    omp_event_handle_t first, second;
    #pragma omp parallel
    {
        #pragma omp single
        {
            Part x;
            #pragma omp task detach(first) shared(value) firstprivate(x)
            { value=x.v; omp_fulfill_event(first); }
            #pragma omp task detach(second) shared(other)
            { other=27; }
            #pragma omp task firstprivate(second)
            { omp_fulfill_event(second); }
            #pragma omp taskwait
        }
    }
    return value!=42 || other!=27;
}
EOF
cat > ownedarray.cpp <<'EOF'
int state=0;
struct A {
 int v;
 A():v(2) {}
 A(const A& a):v(a.v) { __atomic_fetch_add(&state,1,0); }
 ~A() { __atomic_fetch_add(&state,100,0); }
};
int main(){
 int out[8]={};
 #pragma omp parallel
 {
 #pragma omp single
 {
  #pragma omp taskgroup
  {
    for(int i=0;i<8;++i){
      A a[2][3];
      a[1][0].v=i;
      #pragma omp task firstprivate(a)
      { out[i]=a[1][0].v + ++a[0][2].v; }
    }
  }
 }
 }
 if (state!=9648) return 1;
 for (int i=0;i<8;++i) if(out[i]!=i+3) return 2;
}
EOF
cat > template.cpp <<'EOF'
template<class T> int process(T* out, int n){
 #pragma omp parallel num_threads(4)
 {
 #pragma omp single
 {
  for(int i=0;i<n;++i) {
    #pragma omp task depend(out:out[i])
    {out[i]=T(i)*2;}
  }
  #pragma omp taskwait
 }
 }
 return 0;
}
int main(){
 double a[128]={}; process(a,128);
 for(int i=0;i<128;++i) if(a[i]!=i*2)return 1;
}
EOF
cat > overload.cpp <<'EOF'
struct Int {
 int v;
 int* p;
 Int(int* state):v(0),p(state){}
 Int(Int& a):v(a.v),p(a.p){++*p;}
 Int(const Int& a):v(a.v),p(a.p){*p+=10;}
};
int main(){
 int state=0, sum=-1;
 Int x(&state);
 const Int y(&state);
 #pragma omp task firstprivate(x,y) shared(sum) if(0)
 {
  sum = x.v + y.v; }
 return state != 20 || sum != 0;
}
EOF
cat > combined.cpp <<'EOF'
#include <omp.h>
int main(){
 int a[96]={},x=4, y=0, count=0, total=2, last=0;
 #pragma omp parallel masked num_threads(4) filter(2) shared(y)
 { y=omp_get_thread_num(); }
 if(y!=2) return 1;
 #pragma omp parallel master num_threads(4)
 { count=omp_get_num_threads()+omp_get_thread_num(); }
 if(count!=4) return 2;
 #pragma omp parallel masked taskloop num_threads(4) filter(1) default(none) shared(a) firstprivate(x) reduction(+:total) lastprivate(last) grainsize(7) if(parallel:1) if(taskloop:1)
 for(int i=0;i<96;++i) { a[i]=i+x; total+=i; last=i; }
 if (total!=4562 || last!=95 || x!=4) return 3;
 #pragma omp parallel master taskloop simd num_threads(4) simdlen(4) num_tasks(8)
 for(int i=0;i<96;++i) a[i]+=i;
 #pragma omp parallel
 {
    #pragma omp masked taskloop filter(3) nogroup
    for(int i=0;i<96;++i) ++a[i];
    #pragma omp barrier
    #pragma omp master taskloop
    for(int i=0;i<96;++i) ++a[i];
 }
 for(int i=0;i<96;++i) if(a[i]!=2*i+6)return 4;
}
EOF
cat > simd.cpp <<'EOF'
int main(){
  alignas(64) double b[256]={}, a[256]={};
  double total=0;
  #pragma omp parallel
  {
   #pragma omp single
   {
     #pragma omp taskloop simd grainsize(32) simdlen(4) safelen(8) reduction(+:total) if(taskloop:1) if(simd:1)
     for (int i=0;i<256;++i) {a[i]=b[i]+i; total += a[i];}
   }
  }
  return total!=32640;
}
EOF
cat > vec.cpp <<'EOF'
extern "C" void work(double* __restrict__ a, double* __restrict__ b, int n) {
    #pragma omp parallel masked taskloop simd num_threads(4) grainsize(256) simdlen(4)
    for(int i=0;i<n;++i) a[i]=b[i]*3.5+4.;
}
int main(){
    double a[1024]={},b[1024]={};
    work(a,b,1024);
    for(int i=0;i<1024;++i) if(a[i]!=4.)return 1;
}
EOF
omp_include=$("${CXX:-g++}" -print-file-name=include)
for src in life env loops abi private extended counters parallel tr tr2 nestred redplus privateobj dte ownedarray template overload combined simd vec; do
    for opt in -O0 -O3; do
        "${CXX:-g++}" -std=c++23 -fopenmp "$opt" "$src.cpp" -o reference
        timeout 15 ./reference
        "$c" --native-link -fopenmp -I"$omp_include" -std=c++23 "$opt" "$src.cpp" -o run
        timeout 15 ./run
    done
done
for body in \
    'int n=4; volatile int a[n]; @ task firstprivate(a) # { ++a[0]; }' \
    'int a=0; @ task default(none) # { ++a; }' \
    'int a=0; @ task firstprivate(a) shared(a) # { ++a; }' \
    'int a=0; @ taskwait nowait #' \
    'int a=0; @ task depend(in:a) if(0) if(0) # { ++a; }' \
    'int a=0; @ taskloop grainsize(2) num_tasks(4) # for(int j=0;j<3;++j) ++a;' \
    'int a=0; @ taskloop nogroup reduction(+:a) # for(int j=0;j<3;++j) ++a;' \
    'int a=0; @ taskloop simd simdlen(8) safelen(4) # for(int j=0;j<3;++j) ++a;' \
    'int a=0; @ task # { return 1; }' \
    'int a=0; @ task # { throw 1; }'; do
    printf 'int main(){\n%s\n}\n' "$body" | sed 's/#/\n/g;s/@/\n#pragma omp/g' >bad.cpp
    if "$c" --native-link -fopenmp -std=c++23 bad.cpp -o bad 2>err; then exit 1; fi
    grep -q OpenMP err
done
cat > privateglobal.cpp <<'EOF'
int x;
int main(){
 #pragma omp parallel default(none)
 { ++x; }
}
EOF
cat > untied_tls.cpp <<'EOF'
thread_local int ti;
int main(){
 #pragma omp task untied
 { ti+=1; }
}
EOF
cat > constbad.cpp <<'EOF'
struct A { int v; A():v(3){} A(const A& a):v(a.v){} ~A(){} };
int main(){
 const A x;
 #pragma omp task firstprivate(x)
 { ++x.v; }
}
EOF
for src in privateglobal untied_tls constbad; do
    if "$c" --native-object -fopenmp -std=c++23 "$src.cpp" -o bad.o 2>err; then exit 1; fi
    grep -Eq 'OpenMP|read-only' err
done
cat > throw.cpp <<'EOF'
struct T {
 T(){}
 T(const T&) { throw 1; }
};
int main(){
 T x;
 #pragma omp task firstprivate(x)
 {}
}
EOF
if "$c" --native-object -fopenmp -std=c++23 throw.cpp -o bad.o 2>err; then exit 1; fi
grep -q 'may escape OpenMP worker' err
echo 'native OpenMP task and taskloop tests passed'
