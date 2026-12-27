#!/bin/sh
set -eu
ulimit -c 0
c=$(realpath "$1")
cxx=${CXX:-g++}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_WAIT_POLICY=passive
cat >reduce.cpp <<'EOF'
extern "C" int omp_get_thread_num() noexcept;
extern "C" int omp_get_num_threads() noexcept;
struct Sample { double sum; int n; };
void merge(Sample& a, const Sample& b) { a.sum+=b.sum; a.n+=b.n; }
void start(Sample& v) { v.sum=0; v.n=0; }
#pragma omp declare reduction(collect:Sample:merge(omp_out,omp_in)) initializer(start(omp_priv))
#pragma omp declare reduction(collect:int,double:omp_out+=omp_in) initializer(omp_priv=0)
struct State { int n,tag; };
#pragma omp declare reduction(with_tag:State:omp_out.n+=omp_in.n) initializer(omp_priv=State{0,omp_orig.tag})
struct Count {
    int n;
    explicit Count(int x):n(x) {}
    Count& operator=(const Count&)=delete;
};
namespace stats {
struct Counter { int n; };
#pragma omp declare reduction(collect:Counter:omp_out.n+=omp_in.n) initializer(omp_priv=Counter{0})
#pragma omp declare reduction(+:Counter:omp_out.n+=omp_in.n) initializer(omp_priv=Counter{0})
}
struct Metric {
    int n;
    #pragma omp declare reduction(add:Metric:omp_out.n+=omp_in.n) initializer(omp_priv=Metric{0})
};
int check_lookup() {
    stats::Counter a{1},b{2},c{3},d{4};
    Metric metric{5};
    int i0=0;
    #pragma omp parallel for reduction(stats::collect:a) reduction(collect:b) reduction(stats::operator+:c) reduction(+:d,i0) reduction(Metric::add:metric)
    for(int j=0;j<40;++j) { a.n+=j; b.n+=j; c.n+=j; d.n+=j; metric.n+=j; i0+=j; }
    return i0!=780 || a.n!=781 || b.n!=782 || c.n!=783 || d.n!=784 || metric.n!=785 ? 9 : 0;
}
int check_user(int team) {
    Sample s{3.25,1}, a[3]{}, b[5]{};
    double x=0.25;
    int n=7;
    #pragma omp parallel for default(none) reduction(collect:s,a,b[1:3],x,n)
    for(int i=0;i<300;++i) {
        x+=0.5; n++; s.sum+=0.25; s.n++;
        a[i%3].n++; a[i%3].sum+=0.5;
        b[1+i%3].n++; b[1+i%3].sum+=0.25;
    }
    if(x!=150.25 || n!=307 || s.sum!=78.25 || s.n!=301 || b[0].n || b[4].n) return 1;
    for(int i=0;i<3;++i) if(a[i].n!=100 || a[i].sum!=50 || b[i+1].n!=100 || b[i+1].sum!=25) return 2;
    State state{7,3};
    unsigned mask=0;
    #pragma omp parallel reduction(with_tag:state) reduction(|:mask)
    { state.n+=state.tag; mask|=1u<<omp_get_thread_num(); }
    if(state.n!=7+3*team || state.tag!=3 || mask!=(1u<<team)-1) return 3;
    #pragma omp declare reduction(+:Count:omp_out.n+=omp_in.n) initializer(omp_priv=Count(0))
    Count total(5), counts[2]={Count(1),Count(2)};
    int extra=1;
    #pragma omp parallel for reduction(+:total,counts,extra)
    for(int i=0;i<30;++i) { total.n+=i; counts[i%2].n++; extra++; }
    return total.n!=440 || counts[0].n!=16 || counts[1].n!=17 || extra!=31 ? 4 : 0;
}
int check_arrays() {
    int prod[3]={2,2,2},hi[2]={-100,-100},lo[3]={100,100,100};
    double matrix[2][3]{},bin[7]={1,2,3,4,5,6,7};
    #pragma omp parallel for default(none) reduction(*:prod) reduction(max:hi) reduction(min:lo) reduction(+:matrix)
    for(int i=0;i<12;++i) {
        prod[i%3]*=2; matrix[i%2][i%3]+=0.5;
        if(hi[i%2]<i-20) hi[i%2]=i-20;
        if(lo[i%3]>i) lo[i%3]=i;
    }
    if(hi[0]!=-10 || hi[1]!=-9) return 5;
    for(int i=0;i<3;++i) if(prod[i]!=32 || lo[i]!=i || matrix[0][i]!=1 || matrix[1][i]!=1) return 6;
    #pragma omp parallel for default(none) reduction(+:bin[2:])
    for(int i=0;i<50;++i) bin[2+i%5]+=0.5;
    for(int i=0;i<7;++i) if(bin[i]!=i+1+(i>=2?5:0)) return 7;
    return 0;
}
void add(int* p,int lo,int len) {
    #pragma omp parallel for schedule(dynamic,3) reduction(+:p[lo:len])
    for(int i=0;i<160;++i) p[lo+i%len]++;
}
static void add_rows(int (*a)[4],int lo,int n) {
    #pragma omp parallel for reduction(+:a[lo:n][:])
    for(int i=0;i<36;++i) a[lo+i/4%n][i%4]++;
}
int check_sections() {
    int x[3][5][4]{},y[5][4]{},z[3]{};
    #pragma omp parallel for reduction(+:x[1][2:3][0:4],z[1])
    for(int i=0;i<36;++i) { x[1][2+i/4%3][i%4]++; z[1]++; }
    if(z[0] || z[1]!=36 || z[2]) return 10;
    add_rows(y,1,3);
    for(int i=0;i<3;++i) for(int j=0;j<5;++j) for(int k=0;k<4;++k) {
        if(x[i][j][k]!=(i==1&&j>=2?3:0)) return 11;
        if(y[j][k]!=(j>=1&&j<4?3:0)) return 12;
    }
    #pragma omp parallel for reduction(+:y[2][1:2])
    for(int i=0;i<18;++i) y[2][1+i%2]++;
    return y[2][0]!=3 || y[2][1]!=12 || y[2][2]!=12 || y[2][3]!=3 ? 13 : 0;
}
int main() {
    int team=0;
    #pragma omp parallel
    {
        #pragma omp single
        { team=omp_get_num_threads(); }
    }
    int e=check_user(team);
    if(e) return e;
    e=check_lookup();
    if(e) return e;
    e=check_sections();
    if(e) return e;
    e=check_arrays();
    if(e) return e;
    int a[12]={1,2,3,4,5,6,7,8,9,10,11,12};
    add(a,3,5);
    for(int i=0;i<12;++i) if(a[i]!=1+i+(i>=3&&i<8?32:0)) return 8;
}
EOF
cat >simd.cpp <<'EOF'
struct Value { double sum; };
#pragma omp declare reduction(add:Value:omp_out.sum+=omp_in.sum) initializer(omp_priv=Value{0})
int main() {
    Value v{0.5};
    int a[3]{};
    #pragma omp simd reduction(add:v) reduction(+:a[:3])
    for(int i=0;i<60;++i) { v.sum+=0.25; a[i%3]++; }
    return v.sum!=15.5 || a[0]!=20 || a[1]!=20 || a[2]!=20;
}
EOF
for opt in -O0 -O3; do
    for compiler in "$cxx" "$c"; do
        "$compiler" -std=c++23 -fopenmp "$opt" -Werror reduce.cpp -o run
        for t in 1 2 4; do OMP_NUM_THREADS=$t ./run; done
        "$compiler" -std=c++23 -fopenmp-simd "$opt" -Werror simd.cpp -o run
        ./run
    done
done
reject() {
    cat >bad.cpp
    for compiler in "$cxx" "$c"; do
        if "$compiler" -std=c++23 -fopenmp -c bad.cpp -o bad.o >bad.log 2>&1; then
            echo "$compiler accepted $1" >&2
            exit 1
        fi
        grep -q 'error:' bad.log || { cat bad.log; exit 1; }
    done
}
reject duplicate <<'EOF'
#pragma omp declare reduction(u:int:omp_out+=omp_in) initializer(omp_priv=0)
#pragma omp declare reduction(u:int:omp_out+=omp_in)
EOF
reject const_type <<'EOF'
#pragma omp declare reduction(u:const int:omp_out+=omp_in)
EOF
reject predefined <<'EOF'
#pragma omp declare reduction(+:int:omp_out+=omp_in)
EOF
reject external_variable <<'EOF'
int k=1;
#pragma omp declare reduction(u:int:omp_out+=omp_in+k)
int main(){int n=0;
#pragma omp parallel for reduction(u:n)
for(int i=0;i<10;++i)n++;
}
EOF
reject special_name <<'EOF'
#pragma omp declare reduction(u:int:omp_out+=omp_priv)
EOF
reject empty_section <<'EOF'
int main(){int v[4]={};
#pragma omp parallel for reduction(+:v[1:0])
for(int i=0;i<5;++i)v[1]++;
}
EOF
reject bounds <<'EOF'
int main(){int a[5]{};
#pragma omp parallel for reduction(+:a[1:5])
for(int i=0;i<10;++i)a[1]++;
}
EOF
reject nonintegral <<'EOF'
int main(){int a[5]{};
#pragma omp parallel for reduction(+:a[2.5:1])
for(int i=0;i<10;++i)a[2]++;
}
EOF
reject noncontiguous <<'EOF'
int main(){int a[5][3]{};
#pragma omp parallel for reduction(+:a[1:3][0:2])
for(int i=0;i<18;++i)a[1+i/2%3][i%2]++;
}
EOF
reject out_of_scope <<'EOF'
int main(){int v=0;
{
#pragma omp declare reduction(u:int:omp_out+=omp_in)
}
#pragma omp parallel for reduction(u:v)
for(int i=0;i<5;++i)v++;
}
EOF
reject duplicate_variable <<'EOF'
int main(){int v=0;
#pragma omp parallel for reduction(+:v,v)
for(int i=0;i<5;++i)v++;
}
EOF
echo 'native OpenMP declared and array reductions passed'
