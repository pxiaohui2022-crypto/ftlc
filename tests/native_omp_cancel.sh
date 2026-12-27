#!/bin/sh
set -eu
c=$(realpath "$1")
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
cd "$d"
export OMP_DYNAMIC=false OMP_NUM_THREADS=4 OMP_THREAD_LIMIT=4
cat > cancel.cpp <<'EOF'
#include <omp.h>
int main(){
 int a[4]={}, b[4]={}, f=0, s=0, t=0;
 #pragma omp parallel num_threads(4)
 {
   int j=omp_get_thread_num();
   ++a[j];
   #pragma omp cancel parallel if(j==0)
   #pragma omp cancellation point parallel
   #pragma omp barrier
   ++b[j];
 }
 #pragma omp parallel num_threads(4)
 {
    #pragma omp for
    for(int i=0;i<128;++i) {
      #pragma omp cancel for if(cancel: i==0)
      #pragma omp cancellation point for
      if (i==0) ++f;
    }
    #pragma omp sections
    {
     #pragma omp section
     {
       #pragma omp cancel sections
       ++s;
     }
     #pragma omp section
     {
       #pragma omp cancellation point sections
     }
    }
    #pragma omp single
    {
     #pragma omp taskgroup
     {
      #pragma omp task shared(t)
      {
       #pragma omp cancel taskgroup
       ++t;
      }
      #pragma omp task
      {
       #pragma omp cancellation point taskgroup
      }
     }
    }
 }
 int v=omp_get_cancellation()?0:1;
 for(int j=0;j<4;++j) if(a[j]!=1 || b[j]!=v)return 1;
 if(f!=v)return 2;
 if(s!=v)return 3;
 if(t!=v)return 4;
}
EOF
cat > cleanup.cpp <<'EOF'
#include <omp.h>
struct Guard {
 int* p;
 Guard(int* a):p(a){__atomic_fetch_add(p,1,0);}
 ~Guard(){__atomic_fetch_add(p,100,0);}
};
int main(){
 int states[4]={}, after[4]={}, iter=0, task=0, seen=0;
 #pragma omp parallel num_threads(4)
 {
   int j=omp_get_thread_num();
   Guard outer(&states[j]);
   {
    Guard inner(&states[j]);
    #pragma omp cancel parallel if(j==2)
    #pragma omp barrier
    ++after[j];
   }
 }
 int v=omp_get_cancellation()?0:1;
 for(int j=0;j<4;++j) if(states[j]!=202 || after[j]!=v)return 1;
 #pragma omp parallel num_threads(4)
 {
   #pragma omp for schedule(dynamic,3)
   for(int j=0;j<1024;++j){
    Guard guard(&iter);
    #pragma omp cancel for if(j==0)
    #pragma omp cancellation point for
    if(j==0)++seen;
   }
   #pragma omp single
   {
      #pragma omp taskgroup
      {
       #pragma omp task shared(task) if(false)
       {
         Guard g(&task);
         #pragma omp cancel taskgroup
         __atomic_fetch_add(&task,1,0);
       }
      }
   }
 }
 if(task!=101+v) return 2;
 if(iter<101 || iter%101!=0 || seen!=v) return 3;
}
EOF
cat > sections.cpp <<'EOF'
#include <omp.h>
struct Watch {
 int* p;
 Watch(int* value):p(value){ ++*p; }
 ~Watch(){ *p+=10; }
};
int main(){
 int first=0, after=0, next=0, post[4]={}, team[4]={};
 #pragma omp parallel num_threads(4)
 {
  #pragma omp sections
  {
    #pragma omp section
    {
      Watch w(&first);
      #pragma omp cancel sections
      ++after;
    }
    #pragma omp section
    {
      #pragma omp cancellation point sections
    }
  }
  #pragma omp sections
  {
    #pragma omp section
    {
      #pragma omp cancellation point sections
      ++next;
    }
  }
  ++post[omp_get_thread_num()];
 }
 int yes=omp_get_cancellation();
 if(first!=11 || after!=!yes || next!=1)return 1;
 for(int i=0;i<4;++i) if(post[i]!=1)return 2;
 #pragma omp parallel num_threads(4)
 {
   if(omp_get_thread_num()==2) {
     #pragma omp cancel parallel
   }
   #pragma omp single
   {}
   ++team[omp_get_thread_num()];
 }
 for(int i=0;i<4;++i) if(team[i]!=!yes)return 3;
}
EOF
cat > groups.cpp <<'EOF'
#include <omp.h>
int main(){
 int a=0,b=0,post=0,c=0,d=0;
 #pragma omp parallel num_threads(4)
 {
   #pragma omp single
   {
      #pragma omp taskloop num_tasks(1) shared(a,b)
      for(int j=0;j<16;++j) {
        ++a;
        #pragma omp cancel taskgroup if(j==3)
        ++b;
      }
      #pragma omp taskgroup
      {
         #pragma omp task shared(c,d) if(0)
         {
            ++c;
            #pragma omp cancel taskgroup
            ++d;
         }
      }
      ++post;
   }
   #pragma omp for schedule(guided)
   for(int k=0;k<64;++k){
    #pragma omp cancel for if(k==15)
   }
   #pragma omp for
   for(int k=0;k<64;++k) {
      #pragma omp cancellation point for
      __atomic_fetch_add(&post,1,0);
   }
 }
 int yes=omp_get_cancellation();
 if(a!=(yes?4:16)||b!=(yes?3:16))return 1;
 if(c!=1||d!=!yes)return 2;
 if(post!=65)return 3;
}
EOF
cat > mixed.cpp <<'EOF'
#include <omp.h>
int main(){
 int a=9,n=21,q=0;
 #pragma omp parallel
 {
  #pragma omp cancel parallel if(0)
 }
 #pragma omp parallel for firstprivate(a) lastprivate(a) reduction(+:q)
 for(int i=0;i<n;++i) {
   a=i+3;
   q+=i;
 }
 return a!=23||q!=210;
}
EOF
for src in cancel cleanup sections groups mixed; do
    for opt in -O0 -O3; do
        "${CXX:-g++}" -std=c++23 -fopenmp "$opt" "$src.cpp" -o reference
        "$c" --native-link -fopenmp -std=c++23 "$opt" "$src.cpp" -o run
        for enabled in TRUE FALSE; do
            OMP_CANCELLATION=$enabled timeout 12 ./reference
            OMP_CANCELLATION=$enabled timeout 12 ./run
        done
    done
done

for code in \
    '@ cancel parallel # ' \
    '@ parallel # { @ cancel for # }' \
    '@ parallel # { @ cancellation point sections # }' \
    '@ parallel # { @ cancel parallel if(cancel:) # }' \
    '@ parallel # { @ cancellation point parallel if(1) # }' \
    '@ parallel # { @ critical # { @ cancel parallel # } }' \
    '@ taskgroup # { @ cancel taskgroup # }' \
    '@ task # { @ cancel parallel # }' \
    '@ for nowait # for(int i=0;i<8;++i) { @ cancel for # }' \
    '@ for ordered # for(int i=0;i<8;++i) { @ cancel for # }' \
    '@ sections nowait # { @ section # { @ cancel sections # } }'; do
    printf 'int main(){\n%s\n}\n' "$code" | sed 's/#/\n/g;s/@/\n#pragma omp/g' >bad.cpp
    if "$c" --native-link -fopenmp -std=c++23 bad.cpp -o bad 2>err; then exit 1; fi
    grep -q OpenMP err
done
echo 'native OpenMP cancellation tests passed'
