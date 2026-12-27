#include <mpi.h>
#include <omp.h>
#include <cstdio>
#include <cmath>
extern "C" int thread_id();
extern "C" int team_size();
extern "C" int rank_of_world(int*);
extern "C" int reduce_sum(double, double*);
extern "C" double dot(int, const double*, const double*);
extern "C" int singular_values(double*,double*,double*);
int main(int argc, char** argv) {
    int provided, rank=-1, actual=-1, np=0;
    if (MPI_Init_thread(&argc,&argv,MPI_THREAD_FUNNELED,&provided)!=MPI_SUCCESS) return 10;
    MPI_Comm_size(MPI_COMM_WORLD,&np);
    MPI_Comm_rank(MPI_COMM_WORLD,&actual);
    if (provided<MPI_THREAD_FUNNELED || np!=2 || rank_of_world(&rank)!=MPI_SUCCESS || rank!=actual)
        MPI_Abort(MPI_COMM_WORLD,11);
    double val[2]={}, sv[2][3]={};
    int who[2]={-1,-1}, status[2]={-1,-1}, teams[2]={0,0};
    #pragma omp parallel for num_threads(2) schedule(static,1)
    for(int j=0;j<2;++j) {
        who[j]=thread_id(); teams[j]=team_size();
        double x[]={2.,3.,4.}, y[]={7.+rank,11.,13.+j};
        val[j]=dot(3,x,y);
        double a[]={0.,4.,0.,-3.,0.,0.,0.,0.,2.}, work[64];
        status[j]=singular_values(a,sv[j],work);
    }
    double total=0;
    if(reduce_sum(val[0]+val[1],&total)!=MPI_SUCCESS) MPI_Abort(MPI_COMM_WORLD,12);
    int bad=total!=408;
    for (int j=0;j<2;++j){
        bad |= who[j]!=j || teams[j]!=2 || status[j]!=0 || val[j]!=99+2*rank+4*j;
        for (int k=0;k<3;++k) bad |= !(std::abs(sv[j][k]-(4-k))<1e-13);
        std::printf("rank=%d worker=%d team=%d dot=%.0f svd=%g,%g,%g info=%d sum=%.0f\n",rank,who[j],teams[j],val[j],sv[j][0],sv[j][1],sv[j][2],status[j],total);
    }
    MPI_Finalize();
    return bad;
}
