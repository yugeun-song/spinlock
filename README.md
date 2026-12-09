# spinlock

Custom Linux spinlocks written with architecture-specific inline assembly (`x86_64` and `aarch64`), compared against POSIX spinlocks (`pthread_spin_lock`) and POSIX mutexes (`pthread_mutex_lock`), with a correctness test suite and automated benchmark/visualization pipeline.

## Targets

- **OS**: Linux only.
- **Architectures**: `x86_64` and `aarch64` (compile-time `#error` on other targets).
  - **x86-64**: `pause` hint, `lock cmpxchgl` / `xchg` acquire, plain store release (x86-TSO), `rdtsc` backoff timer calibrated against `CLOCK_MONOTONIC`.
  - **aarch64**: `yield` hint, `stlr` release, `cntvct_el0` / `cntfrq_el0` backoff timer; acquire selects **v8.1 LSE** (`casa`/`swpal`/`casl` via `ARCH_LSE=1` / `-march=armv8.1-a`) or **baseline v8.0 LL/SC** (`ldaxr`/`stlxr`/`clrex` via `-march=armv8-a`).
- **Toolchains**: GCC or Clang (GNU11, `-std=gnu11`), GNU Make (`Makefile` + shared `build.mk`). Cross builds follow Linux kernel conventions (`CROSS_COMPILE=`, `LLVM=1`, or `CC=`).

## Layout

| Path | Contents |
|---|---|
| `spinlock.h` | `spin_lock_ttas`, `spin_lock_ttas_park`, `spin_lock_mcs`, and explicit-node `spin_lock_mcs_node` APIs |
| `spinlock.c` | backoff window globals, tick calibration, timed backoff wait, and thread-local MCS node (`g_spin_mcs_thread_local_node`) |
| `spinlock_test.{c,h}`, `main.c` | configurable benchmark harness (`spinlock_test`) |
| `spinlock_check.c` | overlap-detector and misuse correctness suite (`spinlock_check`) |
| `test_bench.py`, `plot.py` | automated sweep (`bench_results.csv`, `bench_meta.json`) and dashboard renderer (`bench_result.png`) |
| `Makefile`, `build.mk` | project config (`Makefile`) and shared Make rules (`build.mk`) |
| `scripts/` | `audit-binaries.py`, `check-column-limit.py` |

Built binaries go to `bin/<arch>-linux-<cc>/<mode>/{spinlock_test,spinlock_check}` and intermediates to `build/<arch>-linux-<cc>/<mode>/`.

## Build and run

The default build uses GNU Make's native `CC` (normally `cc`) with the running
Linux host's architecture. Supply `CROSS_COMPILE=` or a compiler on the command
line for a different target. `TARGET_ARCH=` can assert the requested architecture.
The build checks the compiler's actual Linux target, then compiles and links the
requested sources. A target mismatch or a compiler or linker error stops the build. An explicit `sanitize` goal also fails if its runtime cannot link.

For Clang cross builds, `LLVM=1 CROSS_COMPILE=<prefix>` derives the target
and sysroot from the matching GCC toolchain. Set `SYSROOT=<dir>` to select
headers and libraries explicitly. The same sysroot is used by QEMU user mode.

GNU builds use BFD and GNU `readelf`, and Debug uses gprof where it links.
Clang builds use LLD and `llvm-readelf`. Use GDB for GCC output and LLDB for
Clang output. On targets with the Clang XRay runtime, build with
`CFLAGS=-fxray-instrument LDFLAGS=-fxray-instrument`, set
`XRAY_OPTIONS="patch_premain=true xray_mode=xray-basic"` when running the binary
and analyze its trace with `llvm-xray account --instr_map=<binary> <trace>`.

Run `source scripts/shell-completion.sh` in Bash or Zsh from the repository,
then use Tab after `make` for goals, build targets and options such as
`PROFILE=`. Use `make help` for command descriptions.

With `argcomplete` installed, the same Bash or Zsh script enables Tab completion
for `./scripts/runtime.py` and `./scripts/tools.py` when run from the checkout.


```bash
make                                            # debug and sanitize builds (one job per CPU)
make release                                    # -O2, hardened, PIE, LTO (use for benchmarks)
make LLVM=1                                     # build with clang + lld
make CROSS_COMPILE=aarch64-linux-gnu- check     # cross-build every supported mode
make clean release CROSS_COMPILE=aarch64-linux-gnu- ARCH_LSE=1  # aarch64 v8.1 LSE atomics
make compdb                                      # export compiler commands for editor tools
make help                                       # goals, variables, and programs
```

When switching `ARCH_LSE=0|1`, run `make clean` first because object timestamps do not track the flag.

### Build types

All modes compile with `-std=gnu11 -Wall -Wextra -pedantic -Wshadow -Wno-unused-parameter -Wformat -Werror=format-security -pthread` plus project warnings (`-Wformat=2 -Wstrict-prototypes -Wmissing-prototypes -Wpointer-arith -Wcast-qual -Wwrite-strings -Wvla -Wundef -Wnull-dereference -Wimplicit-fallthrough -Wdouble-promotion -Wconversion -Wsign-conversion`).

- **Debug**: `-O0 -ggdb3 -fno-inline -fno-optimize-sibling-calls -fno-omit-frame-pointer -DSPINLOCK_DEBUG -pg -fno-pie`, no default hardening, `-no-pie -rdynamic`. Every `static inline` helper keeps a real call frame for `gdb`, `perf`, `uftrace`, and `valgrind`; `SPINLOCK_DEBUG` aborts on misuse (unlocking an unheld lock or nesting the single-argument MCS wrapper).
- **Sanitize**: Debug plus `-fsanitize=<SANITIZE> -fno-sanitize-recover=all -ftls-model=local-exec` (`address,undefined` by default). `-ftls-model=local-exec` avoids a GCC 16 `-fsanitize=null` false positive on the extern thread-local MCS node.
- **Release**: `-O2 -g -fexceptions`, stack/CFI hardening, `_FORTIFY_SOURCE=3`, PIE, full RELRO, and LTO.

### Goals and variables

`all`, `debug`, `sanitize`, `release`, `check`, `compdb`, `clean`, `distclean`, `list`, `help`. Variables: `PROFILE=debug|release`, `SANITIZE=<list>` (default `address,undefined`), `CROSS_COMPILE=<prefix>`, `LLVM=1`, `CC=<compiler>`, `ARCH_LSE=0|1`.

## Verification

Build and test in one shell command, or repeat the second command against an
existing build. Substitute the target reported by Make for the example preset.

```sh
make check &&
  python3 scripts/runtime.py test x86_64-linux-gcc
```

Use `python3 scripts/runtime.py --help` to run or debug one binary. For editor
indexes, run `make compdb` followed by `python3 scripts/tools.py index`.

- `make check` builds every supported profile. `python3 scripts/runtime.py test x86_64-linux-gcc` runs `spinlock_check` and a smoke benchmark (`spinlock_test -t 4 -l 0 -i 50000`) in each mode. Cross builds run under `qemu-aarch64 -cpu max -L <sysroot>`. (`SPINLOCK_CHECK_ITERATIONS=<n>` shrinks contended passes, e.g. under Valgrind.)
- `spinlock_check` verifies an independent `__atomic` overlap detector (first calibrated against a broken no-op lock), exact protected counts across up to 8 threads, idle lock state, alignment, thread-local MCS isolation, backoff overflow bounds, and `SIGABRT` misuse traps in Debug builds.
- `python3 scripts/tools.py --help` lists audit, source checks, and editor commands.
- Debug profiling workflows (`./bin/x86_64-linux-gcc/debug/spinlock_test`): works directly with `uftrace`, `perf record --call-graph dwarf`, `gdb`, `strace -c`, and `valgrind`.

Validator summary (x86-64, all five contenders):

| Validator | Scope | Result |
|---|---|---|
| Stress matrix (150 runs, `-C 0-3`) | atomic-count correctness | 150/150 OK |
| `valgrind --tool=memcheck --leak-check=full` | memory errors / leaks | 0 errors (deliberate `SIGABRT` misuse children report 1,152 B TLS) |
| ASan + UBSan (Sanitize build and runtime suite) | memory + UB | clean, 16/16 checks pass |
| `valgrind drd` / `helgrind` / `TSan` | data races | expected false positives on raw inline-asm locks only; 0 warnings on `pspin`/`pmutex` |

## Lock disciplines and usage

- **`spin_lock_ttas`** / **`spin_unlock_ttas`**: TTAS with jittered exponential backoff timed in nanoseconds (`-m`..`-M`, default `32..1024` ns) so backoff is uniform across heterogeneous cores; pure spin.
- **`spin_lock_ttas_park`**: same `struct spinlock_ttas`, sleeping `nanosleep(1 us)` per failed CAS after reaching the backoff cap (stretched by `/proc/self/timerslack_ns`, controlled via `-S`).
- **`spin_lock_mcs`** / **`spin_unlock_mcs`**: FIFO MCS queue lock using a per-thread node (non-nesting); **`spin_lock_mcs_node(lock, node)`** / **`spin_unlock_mcs_node(lock, node)`** accept a caller-owned cache-line-aligned `struct mcs_node` and allow nesting.
- Passing `NULL` to any lock function faults (`SIGSEGV`). On hybrid CPUs (Intel P/E, Arm big.LITTLE), the harness auto-pins to the fastest core class unless `-C` specifies otherwise.

```bash
./bin/x86_64-linux-gcc/release/spinlock_test [options]
```

| Option | Argument | Description | Default |
|---|---|---|---|
| `-t` | `<threads>` | worker threads | `4` |
| `-i` | `<iters>` | acquisitions per thread | `1,000,000` |
| `-l` | `<loops>` | NOP loops inside critical section | ≈ 50 ns |
| `-o` | `<loops>` | NOP loops outside critical section (`0` = saturated) | ≈ 150 ns |
| `-m`, `-M` | `<ns>` | min / max backoff window | `32`, `1,024` |
| `-C` | `<cpulist>` | pin CPUs (e.g. `0-3`, `0,2,4`, or `none`) | fastest core class |
| `-K` | `<locks>` | subset of `ttas,ttas_park,pspin,pmutex,mcs` | all five |
| `-S` | `<ns>` | `PR_SET_TIMERSLACK` (`0` = kernel default, `1` = minimum) | inherited (50,000 ns) |
| `-F` | `text\|csv` | output format | `text` |
| `-P` | `<pages>` | physical placement pages `0`–`63` (e.g. `0-3`) | `0` |

## Benchmark results

*Environment: Intel Core Ultra 5 226V (4 P-cores @ 4.5 GHz + 4 E-cores @ 3.5 GHz), Arch Linux, kernel `7.2.15-arch1-1`, GCC 16.2.1 Release (`-O2`), default timer slack 50,000 ns, workers pinned to P-cores (`-C 0-3`), median of 5 launches × geometric mean of 4 pages (`-P 0-3`), 1,000,000 iterations/thread. Measured NOP cost: 0.056 ns.*

### Default run (`-t 4`: ≈ 50 ns inside, ≈ 150 ns outside)

| Lock | Elapsed (ms) | ns/acq | min/max |
|---|---:|---:|---:|
| `ttas` | 761.2 | 190.3 | 0.92 |
| `ttas_park` | 698.8 | 174.7 | 0.83 |
| `pspin` | 921.4 | 230.4 | 0.96 |
| `pmutex` | 1,190.1 | 297.5 | 0.97 |
| `mcs` | 663.7 | 165.9 | 1.00 |

### 4 threads, saturated empty critical section (`-t 4 -l 0 -o 0`)

| Lock | Elapsed (ms) | ns/acq | min/max |
|---|---:|---:|---:|
| `ttas` (32–1,024 ns backoff) | 271.7 | 67.9 | 0.93 |
| `ttas_park` (spin, then 1 us park) | 38.8 | 9.7 | 0.66 |
| `pspin` (`pthread_spin_lock`) | 364.3 | 91.1 | 0.63 |
| `pmutex` (`pthread_mutex_lock`) | 413.0 | 103.2 | 0.94 |
| `mcs` | 396.7 | 99.2 | 1.00 |

- **Uncontended (`-t 1 -l 0 -o 0`, ns/acq)**: `ttas` 6.0 · `ttas_park` 6.1 · `pspin` 7.6 · `pmutex` 13.2 · `mcs` 14.5.
- **Timer slack (`-S`, `-t 4 -l 0 -o 0`)**: `ttas_park` goes from `37.4 ms` (50,000 ns slack) to `103.7 ms` (`-S 1000`) and `128.0 ms` (`-S 1`); pure-spin `ttas` stays near `265 ms`.
- **Oversubscription (`-t 8` / `-t 16` on 4 P-cores, `-l 0 -o 0`)**: `pmutex` stays at `91` / `99 ns/acq`, `ttas` at `122` / `231 ns/acq`, `pspin` at `182` / `334 ns/acq`, while `mcs` convoys (`662 us` / `1.65 ms` per acquisition).
- **Longer critical section (`-t 4 -l 4096 -o 0`, ≈ 0.23 us held)**: spinlocks converge near the 956 ms serialized floor (`ttas` 1,135 ms, `pspin` 1,129 ms); `mcs` is 1,795 ms and `pmutex` 2,451 ms.
- **Core classes**: keeping workers on one core class avoids P/E asymmetry. On 4 P-cores, `ttas` beats `pspin` across all 15 tested cells (1–25% with work, up to 4.73x saturated).

### Automated sweep and dashboard

`python3 test_bench.py` runs the full sweep (7–14 shuffled launches × 4 pages, dropping `mcs` above the pinned core count to avoid convoying timeouts), writes [`bench_results.csv`](bench_results.csv) and `bench_meta.json`, and calls `plot.py` to render `bench_result.png` (`python3 plot.py` or `python3 test_bench.py --plot-only` redraws from CSV alone).

![Benchmark Result](bench_result.png)

## Coding style

Follows [`c-programming/docs/coding-style.en.md`](https://github.com/yugeun-song/c-programming/blob/main/docs/coding-style.en.md) ([Korean edition](https://github.com/yugeun-song/c-programming/blob/main/docs/coding-style.ko.md)), checked with `.clang-format` and `.clang-tidy`.

Intentional differences:

- Atomic acquire/release steps use inline assembly on `volatile` lock words instead of `__atomic` builtins (sections 3.2 and 7.9), because the assembly is the subject of the project.
- Lock/unlock functions remain `static inline` despite spinning on contention (section 10.6) so the uncontended fast path stays inlined.
- `spinlock_test.c` forward-declares worker routines before the file-scope `gs_contenders` table (section 10.7).
