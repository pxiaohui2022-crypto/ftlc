#include <omp.h>
#include <mpi.h>
#include <mkl.h>
extern "C" int thread_id() { return omp_get_thread_num(); }
extern "C" int team_size() { return omp_get_num_threads(); }
extern "C" int reduce_sum(double local, double *total) {
    return MPI_Allreduce(&local, total, 1, MPI_DOUBLE, MPI_SUM, MPI_COMM_WORLD);
}
extern "C" int rank_of_world(int* rank) { return MPI_Comm_rank(MPI_COMM_WORLD, rank); }
extern "C" double dot(int n, const double* x, const double* y) {
    return cblas_ddot(n, x, 1, y, 1);
}
extern "C" int singular_values(double* a, double* s, double* work) {
    double u[9], vt[9];
    return LAPACKE_dgesvd_work(LAPACK_COL_MAJOR, 'A', 'A', 3, 3, a, 3, s, u, 3, vt, 3, work, 64);
}
