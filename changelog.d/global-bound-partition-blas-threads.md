- Global bound estimate: the sparse QR factorizations of the partition and of
  the basis re-check now run with BLAS on one thread, and the previous thread
  count is restored afterwards. With threaded OpenBLAS the fixed-order
  factorization did not finish on a 3,410-bus model in a process that had
  solved the OPF before; on one thread it took 77 s (#730).
