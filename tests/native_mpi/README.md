# Optional x86-64 Linux integration test

This example uses LP64 oneMKL and Intel MPI. Both files can now be compiled with FTLC.
The kernel object imports MPI, OpenMP and BLAS/LAPACK functions through C linkage.
Use the same MPI ABI at compile and run time, and load just one OpenMP runtime.

With Intel oneAPI activated, run from this directory. Set LINKCC to the patched compiler
and OMP_INCLUDE to the directory containing omp.h (the GCC 16 header was also tested).

For the FTLC-only source build, add the directories containing libmpi.so, libmkl_rt.so
and libiomp5.so to LIBRARY_PATH and LD_LIBRARY_PATH or use explicit -L paths.

```sh
"$LINKCC" --native-link -fopenmp -std=c++26 -O3 -I"$OMP_INCLUDE" -I"$I_MPI_ROOT/include" \
    -I"$MKLROOT/include" -shared -Wl,-z,defs,-z,text kernel.cpp -lmpi -lmkl_rt -liomp5 -o libkernel.so
"$LINKCC" --native-link -fopenmp -std=c++26 -O3 -I"$OMP_INCLUDE" -I"$I_MPI_ROOT/include" \
    host.cpp -L. -lkernel -lmpi -liomp5 -Wl,-rpath,'$ORIGIN' -o run
ldd ./run
OMP_DYNAMIC=FALSE MKL_NUM_THREADS=1 mpirun -np 2 ./run
```

For a separate comparison in which the host compiler handles the parallel loop:

```sh
"$LINKCC" --native-object -std=c++26 -O3 -I"$OMP_INCLUDE" -I"$I_MPI_ROOT/include" \
    -I"$MKLROOT/include" kernel.cpp -o kernel.o
readelf -rW kernel.o
mpiicpx -shared -Wl,-z,defs,-z,text,-z,now -qopenmp -qmkl=parallel kernel.o -o libkernel.so
mpiicpx -std=c++17 -O2 -qopenmp host.cpp -L. -lkernel -Wl,-rpath,'$ORIGIN' -o run
OMP_DYNAMIC=FALSE MKL_NUM_THREADS=1 mpirun -np 2 ./run
```

Repeat with -O0. For the host-only reference, replace the first command with
`mpiicpx -std=c++17 -O2 -fPIC -qopenmp -I"$MKLROOT/include" -c kernel.cpp -o kernel.o`.
The two ranks each use two workers. Their four dot products are 99, 103, 101 and 105.
Each SVD must return 4, 3 and 2, and both ranks must receive 408 from MPI_Allreduce.
All MPI calls occur on the initializing thread.
