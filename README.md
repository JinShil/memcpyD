# memcpyD
An experiment to explore implementing memcpy in D

## Why?
D currently has a hard dependency on the C standard library.  I believe the reasons for that have more to do with expediency than deliberate intent.  D would be more portable and easier to cross-compile to new platforms if users didn't have to obtain a C toolchain to use D.  D's utilization of the C standard library is also rather poor; it only uses the few fundamental building blocks: `memcpy`, `memcmp`, and `malloc` & friends.  Those can all be eventually re-implemented in D.

Also, due to the fact that at one time D did not have templates or compile-time execution, many implementations in the D runtime are using runtime type information.  Modern D has templates and compile-time execution, so by rewriting the D runtime implementations using those metaprogramming facilities, we can potentially achieve better performance.  For example, D can use the compile-time type information (e.g. size and alignment) to generate code optimized to those factors.  Also, if replaced with templates, the features of D that utilize those runtime implementations could be used in [-betterC](https://dlang.org/spec/betterc.html) code, which currently doesn't support runtime type information.  To do that, however, we need templated building blocks like `memcpy` and `memcmp` to take advantage of the compile-time type information.  Like C's `memcpy(void* dst, void* src, size_t length)`, `memcpyD(T)(ref T dst, const ref T src)` takes the destination first. The template derives the copy length from `T.sizeof`.  The strongly typed API will also be more suitable for code leveraging D's compiler guarantees like `@safe`.

It is unlikely this code will ever be used by D programmers directly.  This is because D already has syntax like `dst[] = src[]`.  That syntax gets lowered to the aforementioned runtime implementations, and those runtime implementations will instantiate a memcpyD template as necessary.  The goal with `memcpyD` is to create a suitable replacement for `memcpy` in the druntime.

Although grossly incomplete, the current implementation of `memcpyD` is cohesive and simple.  This makes it much easier to understand, predict, port, and enhance.  Many implementations in C, on the other hand, are quite complex, and due to the special treatment it's given by the compiler, the only way to know what's actually happening is to decompile the executable and analyze the assembly code (Yuck!).

It is not a goal of this endeavor to implement a faster `memcpy` in D, but rather to implement a suitable substitute in D.  But, if we manage to squeeze some more performance out of the D implementation, that'd be great!

## Using memcpyD

Import the implementation with `import memcpyd : memcpyD;` and call `memcpyD(dst, src)` with distinct, non-overlapping objects of the same type. Struct copies include padding and support sizes that are not powers of two.

When the target CPU supports AVX on x86-64, `memcpyD` normally calls `copyAVX` for structs from **81 bytes** to just under 2 GiB. The helper uses unaligned 256-bit loads and stores (`vmovdqu`) and requires only AVX. Copies through 256 bytes are fully unrolled. Larger copies use a 128-byte loop. Structs of 2 GiB or more use `rep movsb` to avoid overflowing the signed 32-bit address offsets in the AVX code.

**Why 81 bytes?** In the benchmark loop, DMD 2.114.0 with `-O -inline` inlines the five 16-byte transfers for an 80-byte copy. Adding one byte requires a sixth transfer, and DMD emits a call to `copyUnaligned`. Once the copy already costs a call, `copyAVX` can do the same work in three 32-byte transfers at offsets 0, 32 and 49. The last transfer repeats 15 bytes and ends exactly at the object boundary. The cutoff depends on the compiler and workload.

At 64 and 96 bytes, DMD can inline two or three 32-byte transfers when both addresses are 32-byte aligned. The code checks both addresses at runtime to handle packed fields. If either address is misaligned, a 64-byte copy uses four inline 16-byte transfers and a 96-byte copy uses `copyAVX`.

At 1 KiB and above, `T.alignof` selects how the AVX loop starts. Types aligned to 32 bytes or more skip the initial alignment step. For 16-byte alignment, the code copies the first 16 bytes and advances by either 0 or 16 bytes. For smaller alignments, it copies the first 32 bytes and advances to the next 32-byte boundary if needed. All three paths use `vmovdqu` so packed fields can start at any address.

The AVX loop copies 128 bytes at a time, then copies the tail using the original source and destination addresses. This keeps the reads moving forward through cold memory. For a byte-aligned 4 KiB struct, the loop runs 31 times after the initial 32-byte copy. The last four transfers cover bytes 3968 through 4095 regardless of the alignment shift.

For a partial AVX transfer, the compiler selects the smallest power of two that covers the remaining bytes. The transfer ends at the object boundary. For example, a 132-byte copy ends with a 4-byte move. A 137-byte copy ends with a 16-byte move that repeats 7 bytes.

For 57–60 bytes, `memcpyD` copies 48 bytes in three 16-byte transfers, then uses an 8-byte move and a final 1-, 2- or 4-byte move.

Plain, assignable structs without indirections or custom assignment can be copied from `@safe` code. Other structs require `@system` code. A byte copy bypasses copy constructors and assignment operators, so callers must manage the lifetime of any resources the struct owns.

### Large copies with AVX-512

For structs from **24 MiB** to just under **2 GiB**, x86-64 DMD builds targeting AVX check [CPU and OS support for AVX-512F](https://cdrdv2-public.intel.com/671436/253665-sdm-vol-1.pdf#page=384) at runtime. Use the usual `-mcpu=native` build. If either check fails, the copy uses `copyAVX`. Smaller copies skip the check entirely.

`copyAVX512` uses DMD's [`db` directive](https://dlang.org/spec/iasm.html) to encode four unaligned 64-byte loads and four [non-temporal stores](https://intel.github.io/SDM/instruction/MOVNTDQ.html) per iteration. It uses `rep movsb` to reach a 64-byte destination boundary and to copy the final 0–255 bytes. An `sfence` orders the streaming stores before the caller's subsequent stores.

**Why 24 MiB?** On the Ryzen 9 7900X, streaming stores slowed repeated copies at 16 MiB, broke even near 18 MiB and consistently helped by 24 MiB. The best cutoff depends on cache size and how soon the destination is read again. In a separate test reusing the same buffers, throughput rose from **24.28 to 31.73 GB/s** at 24 MiB and **18.48 to 26.93 GB/s** at 64 MiB. These are means over six rounds and four offset pairs per size, using DMD 2.114.0 with `-O -inline -mcpu=native -betterC` before and after the change.

## Cold-memory results

On the AMD Ryzen 9 7900X, DMD assignment led one byte below 24 MiB. At 24 MiB, `memcpyD` switched to AVX-512 streaming stores and reached **25.88 GB/s**. It led at all 16 byte-aligned sizes tested from 24 MiB through 2 GiB + 1 byte. Throughput stayed near **26 GB/s** when `memcpyD` switched to `rep movsb` at 2 GiB.

![Cold copy throughput for four native builds from 1 byte through 2 GiB + 1 byte. The memcpyD line jumps from 21.43 to 25.88 GB/s at 24 MiB.](images/linux-ryzen-9-7900x.png)

The graph shows the best of three runs for each size and implementation. Each run averages 16 source and destination offset pairs. Markers identify powers of two and 24 MiB. The table shows the individual boundaries that overlap on the logarithmic axis. All rates are in GB/s.

| Size | [Platform memcpy](benchmarks/linux-ryzen-9-7900x-memcpy.txt) | [memcpyD](benchmarks/linux-ryzen-9-7900x-memcpyd.txt) | [GCC assignment](benchmarks/linux-ryzen-9-7900x-gcc.txt) | [DMD assignment](benchmarks/linux-ryzen-9-7900x-dmd.txt) |
| --- | ---: | ---: | ---: | ---: |
| 64 B | 3.33 | 3.51 | 3.49 | 1.99 |
| 1 KiB | 8.38 | 9.17 | 8.35 | 8.45 |
| 2 KiB | 8.02 | 9.35 | 7.99 | 9.01 |
| 4 KiB | 10.10 | 10.12 | 9.63 | 11.09 |
| 8 KiB | 10.94 | 13.06 | 10.86 | 11.05 |
| 16 KiB | 14.78 | 17.40 | 14.33 | 14.57 |
| 32 KiB | 18.10 | 20.49 | 17.64 | 17.30 |
| 256 KiB | 23.76 | 24.33 | 23.37 | 20.45 |
| 16 MiB | 23.67 | 24.52 | 23.57 | 23.75 |
| 24 MiB − 1 B | 20.26 | 21.43 | 20.74 | 23.93 |
| 24 MiB | 20.48 | 25.88 | 20.40 | 23.83 |
| 24 MiB + 1 B | 19.61 | 25.53 | 19.15 | 23.75 |
| 64 MiB | 19.24 | 25.77 | 19.09 | 21.83 |
| 2 GiB − 1 B | 19.58 | 26.08 | 18.46 | 20.73 |
| 2 GiB | 19.66 | 25.98 | 18.62 | 20.63 |
| 2 GiB + 1 B | 19.67 | 25.98 | 18.87 | 20.61 |

The column headings link to the complete byte-aligned results, including all three runs. The [16-byte](benchmarks/align16/) and [32-byte](benchmarks/align32/) type alignment results are separate. Each alignment uses offsets that respect its declared type.

The 36 runs took place sequentially on logical CPU 8 on December 20, 2026, under Debian GNU/Linux (forky/sid) with glibc 2.43. GCC 16.2.0 used `-O3 -march=native`. DMD 2.114.0 used `-O -inline -mcpu=native` for all three D drivers. The byte-aligned GCC runs were repeated after matching the C buffer layout to the D drivers. Only the matched results appear here.

## How to run

From the repository root, run the [test runner](test-all.d) with DMD. Use `--dry-run` to see every compiler option and command without starting the tests.

```sh
dmd -run test-all.d --dry-run
dmd -run test-all.d
```

The runner prints each command before executing it and saves the commands in `benchmarks/local/commands.txt`. It runs the D unit tests, builds all four native drivers and runs them one at a time for three rounds per type alignment. It checks that every driver measured the same sizes within each alignment. Allow about **2½ hours** on a Ryzen 9 7900X and **6 GiB of available RAM** for the source, destination and reference data.

Each run replaces the local output files in `benchmarks/local/`. This directory contains the executables, individual runs, best-of-three results and `comparison.png` for byte-aligned structs. The `align16/` and `align32/` subdirectories keep the extra type alignment results separate. The recorded results linked above stay unchanged. The full suite requires DMD, GCC and Gnuplot. Use `dmd -run test-all.d --no-plot` to run without Gnuplot.

### Individual benchmarks

Each executable times one operation. The D drivers share the [cold-memory benchmark](benchmarks/cold.d). The C driver uses the same sizes, offsets, buffer spacing, batch limits, cache flushes and timing budget.

| Driver | Timed operation |
| --- | --- |
| [test-memcpy.d](test-memcpy.d) | Call the platform's `memcpy` through a function pointer so the compiler cannot substitute inline moves. |
| [test-memcpyd.d](test-memcpyd.d) | Call [`memcpyD(dst, src)`](memcpyd.d), specialized for each struct type. |
| [test-gcc.c](test-gcc.c) | Let GCC compile C struct assignment, `*dst = *src`. |
| [test-dmd.d](test-dmd.d) | Let DMD compile D struct assignment, `dst = src` with `ref` parameters. |

The compilers can choose how to implement struct assignment, including calling `memcpy`. Each driver verifies the destination and checks that the source is unchanged after timing.

Build on the machine you want to measure. DMD's `-mcpu=native` and GCC's `-march=native` select CPU features at compile time. Rebuild when moving to a different CPU. The benchmark requires x86-64 with `CLFLUSH` and 64-byte cache lines. To build a single driver, use its command below.

```sh
dmd -O -inline -mcpu=native -of=test-memcpy test-memcpy.d
dmd -O -inline -mcpu=native -of=test-memcpyd test-memcpyd.d memcpyd.d
gcc -std=c11 -O3 -march=native -o test-gcc test-gcc.c
dmd -O -inline -mcpu=native -of=test-dmd test-dmd.d
```

Each byte-aligned run covers **193 sizes**. It measures every size from 1 to 128 bytes, every larger power of two through 2 GiB, and additional sizes around the implementation boundaries. These include the start of the AVX loop above 256 bytes, the alignment step at 1 KiB, streaming stores at 24 MiB and the switch to `rep movsb` at 2 GiB. The D drivers split the two largest structs into two fields to stay within DMD's limit of `int.max` bytes per static array.

Use `average` to combine all 16 pairs of source and destination offsets of 0, 1, 32 and 63 bytes from a 64-byte boundary. Omit it to print a row per offset pair. To time one of the compiled sizes, give its byte count after `average`. For example, these commands check the three paths on an AVX-512 machine.

```sh
./test-memcpyd average 25165823    # 24 MiB minus one byte
./test-memcpyd average 25165824    # 24 MiB
./test-memcpyd average 2147483648  # 2 GiB
```

For a single run, use `./test-memcpy average > memcpy.txt` and `rdmd plot.d memcpy.txt`. The plot reads each series name from its header. Omit `--output` for an interactive graph.

To reproduce the graph above from the recorded results, run the following command.

```sh
base=benchmarks/linux-ryzen-9-7900x
rdmd plot.d --title="Cold-memory copy throughput   ·   AMD Ryzen 9 7900X   ·   Native builds" \
    --output=images/linux-ryzen-9-7900x.png \
    "$base-memcpy.txt" "$base-memcpyd.txt" "$base-gcc.txt" "$base-dmd.txt"
```

### How the benchmark keeps memory cold

Each driver starts each batch with **cold source and destination buffers**. The benchmark uses [`CLFLUSH`](https://cdrdv2-public.intel.com/814198/248966-Optimization-Reference-Manual-V1-049.pdf#page=338) on every cache line that overlaps either buffer. This evicts data left in cache by initialization, verification or earlier copies. Flushing the destination matters because a cached line can make a write cheaper.

The benchmark [orders the flushes with `MFENCE`](https://www.amd.com/content/dam/amd/en/documents/processor-tech-docs/programmer-references/24594.pdf#page=186). It waits for pending writes before eviction so they cannot refill a flushed line, then waits for eviction to finish before starting the timer.

Each copy in a batch uses a separate pair of buffers. A batch holds up to 256 pairs and up to 1 MiB of payload per side, or one pair when a single object exceeds 1 MiB. A spare cache line between buffers and a shuffled access order reduce hardware prefetching of upcoming copies. The CPU can still prefetch data during a copy, especially for large buffers.

Before timing each offset pair, the drivers fill the source from the same nonzero reference pattern and clear the destination. After timing, they compare both buffers against the reference. This catches skipped bytes and reversed copies even when the source and destination end up equal.

The 200 ms budget per implementation and offset pair includes cache preparation. Throughput counts only the payload bytes and the time spent copying, including a final `MFENCE` to wait for buffered stores. Batching spreads the cost of reading the clock and waiting for stores across multiple copies.

### Type alignment

The runner also measures structs declared with 16-byte and 32-byte alignment. A byte-aligned type at a 32-byte address still compiles with `T.alignof == 1`, so pointer offsets alone cannot exercise every AVX loop prefix. The two extra builds measure 16 and 15 sizes respectively, including the nearest valid sizes below and above 1 KiB and 24 MiB. Offsets are 0, 1, 2 and 3 times the declared alignment.

For individual builds, add `-version=BenchmarkAlign16` or `-version=BenchmarkAlign32` to the DMD command and `-DBenchmarkAlign16` or `-DBenchmarkAlign32` to GCC.

### Unit tests

```sh
dmd -mcpu=native -unittest -main -run memcpyd.d
dmd -mcpu=native -unittest memcpyd.d -run test-memcpyd.d
dmd -mcpu=native -unittest -run test-memcpy.d
dmd -mcpu=native -unittest -run test-dmd.d
```
