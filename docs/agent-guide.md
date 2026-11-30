# spinlock

Three custom spinlocks written in x86-64 and aarch64 inline assembly: `spin_lock_ttas`, `spin_lock_ttas_park` and `spin_lock_mcs`. A benchmark compares them with `pthread_spin_lock` and `pthread_mutex_lock`, and a correctness suite tests them.

- Read `README.md` first. "Supported Platforms" describes each lock and its assembly on each architecture, "Source layout" maps the files, and "Stability & Sanity Checks" describes the correctness suite.
- `make check` builds Debug, Sanitize and Release and runs two tests in each: `spinlock_check` and a short benchmark whose atomic counts must all be OK. `build.mk` defines the goal and `Makefile` the tests. `make all` runs no tests.
- On an x86 host, `make check CC=aarch64-linux-gnu-gcc` cross-builds for aarch64 and runs the tests under `qemu-aarch64`. `README.md`, section "aarch64", shows how to build the LSE variant.
- The code follows the c-programming coding style, and the "Code Style" item of `README.md` lists where it differs. `.clang-format` holds the formatting part, and `make tidy` runs the checks in `.clang-tidy`.
- `build.mk` is shared with the other repositories that build with Make. Put flags for this project only in `Makefile`.
- `test_bench.py` runs the benchmark sweep and writes `bench_results.csv` and `bench_meta.json`. `plot.py` draws `bench_result.png` from the CSV alone. The numbers under "Benchmark Results" in `README.md` come from a sweep on the machine named there.

## 6. Fail fast at dead ends

When a dispatch enumerates a closed set of cases — across preprocessor
branches (`#if`/`#elif`), C control flow (`if`/`else if`, `switch`), build
scripts (CMake, Make), or helper scripts — do not end the chain at
`else if` or omit `default`. Terminate it with an explicit `else` or
`default` branch that logs or prints the diagnostic context (the offending
value, state, or configuration) and fails immediately (`#error`, `abort`,
non-zero exit, or `FATAL_ERROR`). Crashing clearly with the cause is
better than continuing in an undefined or half-working state. Leave
optional filters and binary feature toggles out of this rule when falling
through is the intended normal path.
