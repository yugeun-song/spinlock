# spinlock

Three custom spinlocks written in x86-64 and aarch64 inline assembly: `spin_lock_ttas`, `spin_lock_ttas_park` and `spin_lock_mcs`. A benchmark compares them with `pthread_spin_lock` and `pthread_mutex_lock`, and a correctness suite tests them.

- In `README.md`, "Targets" describes the assembly on each architecture, "Layout" maps the files, "Lock disciplines and usage" describes each lock, and "Verification" describes the correctness suite.
- `make check` builds Debug, Sanitize and Release and runs two tests in each: `spinlock_check` and a short benchmark whose atomic counts must all be OK. `build.mk` defines the goal and `Makefile` the tests. `make all` runs no tests.
- On an x86 host, `make check CROSS_COMPILE=aarch64-linux-gnu-` cross-builds for aarch64 and runs the tests under `qemu-aarch64`. `README.md`, section "Build and run", shows how to build the LSE variant (`ARCH_LSE=1`).
- The code follows the c-programming coding style, and the "Coding style" section of `README.md` lists where it differs. `.clang-format` holds the formatting part, and `make tidy` runs the checks in `.clang-tidy`.
- `build.mk` is shared with the other repositories that build with Make. Put flags for this project only in `Makefile`.
- `test_bench.py` runs the benchmark sweep and writes `bench_results.csv` and `bench_meta.json`. `plot.py` draws `bench_result.png` from the CSV alone. The numbers under "Benchmark results" in `README.md` come from a sweep on the machine named there.
