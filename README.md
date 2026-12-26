# memcpyD
An experiment to explore implementing memcpy in D

## Why?
D currently has a hard dependency on the C standard library.  I believe the reasons for that have more to do with expediency than deliberate intent.  D would be more portable and easier to cross-compile to new platforms if users didn't have to obtain a C toolchain to use D.  D's utilization of the C standard library is also rather poor; it only uses the few fundamental building blocks: `memcpy`, `memcmp`, and `malloc` & friends.  Those can all be eventually re-implemented in D.

Also, due to the fact that at one time D did not have templates or compile-time execution, many implementations in the D runtime are using runtime type information.  Modern D has templates and compile-time execution, so by rewriting the D runtime implementations using those metaprogramming facilities, we can potentially achieve better performance.  For example, D can use the compile-time type information (e.g. size and alignment) to generate code optimized to those factors.  Also, if replaced with templates, the features of D that utilize those runtime implementations could be used in [-betterC](https://dlang.org/spec/betterc.html) code, which currently doesn't support runtime type information.  To do that, however, we need templated building blocks like `memcpy` and `memcmp` to take advantage of the compile-time type information.  Like C's `memcpy(void* dst, void* src, size_t length)`, `memcpyD(T)(ref T dst, const ref T src)` takes the destination first. The template derives the copy length from `T.sizeof`.  The strongly typed API will also be more suitable for code leveraging D's compiler guarantees like `@safe`.

It is unlikely this code will ever be used by D programmers directly.  This is because D already has syntax like `dst[] = src[]`.  That syntax gets lowered to the aforementioned runtime implementations, and those runtime implementations will instantiate a memcpyD template as necessary.  The goal with `memcpyD` is to create a suitable replacement for `memcpy` in the druntime.

Although grossly incomplete, the current implementation of `memcpyD` is cohesive and simple.  This makes it much easier to understand, predict, port, and enhance.  Many implementations in C, on the other hand, are quite complex, and due to the special treatment it's given by the compiler, the only way to know what's actually happening is to decompile the executable and analyze the assembly code (Yuck!).

It is not a goal of this endeavor to implement a faster `memcpy` in D, but rather to implement a suitable substitute in D.  But, if we manage to squeeze some more performance out of the D implementation, that'd be great!

## Compiler-generated copies

The compiler or runtime can generate a call with just the destination and source. The two objects must have the same type and must not overlap. A struct copy includes padding.

```d
import memcpyd : memcpyD;

struct Packet { ubyte[4096] bytes; }
Packet dst, src;

memcpyD(dst, src);
```

Plain, assignable structs without indirections or custom assignment can be copied from `@safe` code. Other structs require `@system` code. A byte copy bypasses copy constructors and assignment operators, so callers must manage the lifetime of any resources the struct owns.

### How the implementation selects a copy

The compiler knows `T.sizeof` and `T.alignof`, but generally cannot tell when the program will read the copy. The x86-64 AVX build favors throughput when the program reuses the buffers or reads the destination soon after copying. A packed field can have weaker alignment than its type, so the code also checks the actual addresses before using aligned stores.

| Struct size | Implementation |
| --- | --- |
| 1–80 B | Inline scalar and unaligned 16-byte transfers |
| 81–256 B | Unrolled 32-byte AVX transfers |
| 257–511 B | 256-byte AVX loop and a fixed tail |
| 512 B to <16.125 MiB | Cached AVX loop with a type-dependent alignment step |
| 16.125 to <17.5 MiB | Stream the first 2 MiB and cache the rest |
| 17.5 to <18.5 MiB | Stream the first 4 MiB and cache the rest |
| 18.5 to <21 MiB | Stream the first 8 MiB and cache the rest |
| 21 to <30 MiB | Cache the whole destination and prefetch the source 2 KiB ahead |
| 30 MiB and above | Streaming AVX stores |

**Aligned copies.** At multiples of 32 bytes from 64 through 320 bytes, two 32-byte-aligned addresses enable inline vector assignments. Misaligned copies use the general path in the table. DMD 2.114.0 with `-O -inline` can inline five unaligned 16-byte transfers. The next transfer at 81 bytes costs a call, so the helper uses three 32-byte transfers at offsets 0, 32 and 49.

**Boundaries.** A partial transfer ends exactly at the object boundary. For example, a 59-byte copy uses 16-byte moves at offsets 0, 16, 32 and 43. The last move repeats five bytes. For a 132-byte copy the last move is four bytes wide. Neither case reads or writes past the object.

**Cached loop.** From 512 bytes, the helper reserves up to 32 bytes at the front so it can align the destination. For 16-byte-aligned types it reserves 16 bytes. Types aligned to at least 32 bytes skip this step. The loop uses unaligned instructions throughout to handle packed fields. The fixed tail uses the original pointers, so the prefix adjustment cannot leave a gap.

**Large copies.** A 16 MiB source and destination together occupy 32 MiB, the L3 capacity shared by the benchmark core and its neighbors on this Ryzen. Streaming some destination lines reduces pressure on that cache. For the rest of the copy, `prefetchnta` fetches the source 8 KiB ahead while ordinary stores keep the destination available for reuse. At 21 MiB the selection changes back to ordinary stores throughout the copy with a shorter prefetch distance. All prefetches stay within the source.

**Streaming loop.** `rep movsb` copies the leading bytes up to a 64-byte destination boundary and the final 0–127 bytes. Each full batch uses four unaligned AVX loads and four non-temporal stores. An `sfence` orders these stores before later stores. The loop uses 64-bit counters and small displacements even at 2 GiB and above. It needs no AVX-512 instructions or runtime CPU probe.

In a [matched comparison of AVX and AVX-512](benchmarks/tuning/README.md#avx-and-avx-512), both loops used the same traversal direction and prefetch policy. Across the 44 size and alignment combinations covered by the previous AVX-512 path in the main suite, AVX-512 was 0.61% slower at the median for cold copies and 0.08% slower for repeated copies on the Ryzen 9 7900X.

On the Ryzen 9 7900X, forward streaming can stall when the destination lies just ahead of the source modulo 2 MiB. The helper walks whole batches backwards when `(dst - src) & 0x1fffff` is below 4096. The non-overlap requirement still applies. It prefetches 4 KiB in the direction of travel, except near multiples of 32 MiB of address separation. It stops prefetching before either address would leave the source.

Without AVX, the x86-64 build uses scalar and available 16-byte transfers below 1 KiB and `rep movsb` from 1 KiB onward.

### Choosing between cached and streaming stores

The old 17 MiB jump came from switching the entire copy from cached to streaming stores. We ran both loops on both sides of that cutoff. With cold buffers, adding one byte left the cached loop at **23.16 GB/s** and changed the streaming loop from **27.44 to 27.43 GB/s**. Streaming was already faster for cold copies below 17 MiB.

The [matched comparison](benchmarks/tuning/linux-ryzen-9-7900x-transition.csv) also tested the previous formula that varied the streaming portion from 16 to 20 MiB. Each rate below is in GB/s for byte-aligned types. We averaged the five-round medians over 16 offset pairs. These tests use shorter timing budgets than the four-driver cold benchmark.

| Size | Workload | All cached | All streaming | Previous formula | `memcpyD` |
| --- | --- | ---: | ---: | ---: | ---: |
| 17 MiB − 1 B | Cold | 23.16 | 27.44 | 25.82 | 25.59 |
| 17 MiB − 1 B | Reuse | 31.88 | 31.84 | 44.05 | 46.14 |
| 17 MiB | Cold | 23.16 | 27.43 | 25.79 | 25.52 |
| 17 MiB | Reuse | 32.07 | 31.86 | 43.77 | 46.33 |
| 17 MiB + 1 B | Cold | 23.25 | 27.52 | 25.91 | 25.56 |
| 17 MiB + 1 B | Reuse | 32.12 | 31.86 | 44.12 | 46.53 |

At 17 MiB, streaming the first 2 MiB and caching the rest gave up 7.0% of cold throughput compared with full streaming. The same choice gained 45.4% on repeated copies. With an immediate read of one byte per destination cache line, it gained 15.3% on cold buffers and 58.1% on reused buffers.

Across 62 size and type alignment combinations from 16 MiB up to 30 MiB, the median change from the previous formula was **+13.2% with reuse** and **−6.4% for cold copies**. The [tuning notes](benchmarks/tuning/README.md#store-selection-around-17-mib) cover the other workloads and the tradeoff at 30 MiB. These measurements describe this Ryzen 9 7900X. Cache capacity, other activity on the processor and how soon the program reads the destination affect the best choice.

## Cold-memory results

On the Ryzen 9 7900X, `memcpyD` led the four drivers in **29 of 45** tested size and type alignment combinations from 16 to below 21 MiB, **17 of 43** from 21 to below 30 MiB and **all 29** at 30 MiB and above. DMD assignment led the remaining cases in those ranges. The separate streaming control used for tuning can beat all four on cold buffers.

For byte-aligned copies, the switch to full streaming at 30 MiB increased cold throughput from 24.83 GB/s one byte below the cutoff to 26.63 GB/s at the cutoff. The chart shows the measured bounds at every size.

**[Interactive throughput chart](images/linux-ryzen-9-7900x.html)** · [Raw offset measurements](benchmarks/offsets/)

Open the HTML file in a browser and hover over the graph to inspect a copy size. The table on the right shows each series' **lowest** and **highest** rates in GB/s. Beneath each rate, the pair gives the **(destination, source)** offsets in bytes. Tied rates list every matching pair. Click to keep a size selected.

**Drag across the graph** in either direction to zoom in. The selection snaps to measured copy sizes and fills the chart width. The vertical axis adjusts to the visible series. Drag again to narrow the range, or choose exact endpoints with **From** and **To**. Use **Reset zoom** or press **Esc** to see all sizes again.

The **14 – 20 MiB** and **20 – 32 MiB** presets cover the old and current streaming cutoffs. If viewing the repository on GitHub, download the HTML file first. The chart works offline.

Each driver measures all **16 offset pairs** once per copy size and type alignment. The chart shades the range from the slowest to the fastest pair for byte-aligned types. The results table below reports the arithmetic mean of the same 16 rates in decimal GB/s. At 32 MiB − 256 B, for example, DMD assignment ranged from 0.74 GB/s at (0, 63) to 22.88 GB/s at (1, 32) and averaged 11.67 GB/s.

To inspect sizes that occupy the same pixel on the full log scale, set **From** to **30 MiB − 1 B** and **To** to **30 MiB + 1 B**. The chart spreads those three measurements across the plot. Use the arrow keys on the graph to step through them.

| Copy size | [memcpyD](benchmarks/linux-ryzen-9-7900x-memcpyd.txt) | [Platform memcpy](benchmarks/linux-ryzen-9-7900x-memcpy.txt) | [GCC assignment](benchmarks/linux-ryzen-9-7900x-gcc.txt) | [DMD assignment](benchmarks/linux-ryzen-9-7900x-dmd.txt) |
| --- | ---: | ---: | ---: | ---: |
| 64 B | 3.49 | 3.24 | 3.52 | 1.97 |
| 128 B | 4.66 | 4.60 | 4.78 | 3.68 |
| 512 B | 8.21 | 8.02 | 8.31 | 7.35 |
| 1 KiB | 9.05 | 8.27 | 7.98 | 8.31 |
| 2 KiB | 9.33 | 7.87 | 7.87 | 8.86 |
| 4 KiB | 11.44 | 9.04 | 9.19 | 11.03 |
| 8 KiB | 11.02 | 9.06 | 9.26 | 10.76 |
| 64 KiB | 21.73 | 19.71 | 19.57 | 18.56 |
| 256 KiB | 23.89 | 22.26 | 22.21 | 19.86 |
| 4 MiB | 24.27 | 23.32 | 23.84 | 23.69 |
| 15 MiB | 23.58 | 22.66 | 23.50 | 23.68 |
| 16 MiB | 24.88 | 24.68 | 24.69 | 24.24 |
| 16.5 MiB | 24.99 | 24.04 | 23.79 | 23.83 |
| 17 MiB − 1 B | 25.21 | 23.50 | 23.96 | 23.98 |
| 17 MiB | 24.98 | 23.73 | 24.04 | 23.92 |
| 18 MiB | 25.19 | 22.94 | 22.69 | 24.28 |
| 19 MiB | 25.94 | 22.45 | 22.67 | 24.14 |
| 20 MiB | 26.05 | 22.14 | 22.42 | 24.30 |
| 21 MiB | 24.49 | 21.81 | 21.51 | 24.15 |
| 24 MiB | 24.80 | 21.04 | 21.05 | 24.30 |
| 28 MiB | 24.57 | 19.51 | 19.66 | 24.16 |
| 29 MiB | 23.78 | 19.49 | 19.34 | 24.22 |
| 30 MiB − 1 B | 24.83 | 19.23 | 19.77 | 24.34 |
| 30 MiB | 26.63 | 19.59 | 19.49 | 24.23 |
| 31 MiB | 26.26 | 19.58 | 19.28 | 24.15 |
| 32 MiB − 256 B | 26.63 | 4.71 | 4.74 | 11.67 |
| 32 MiB | 25.59 | 18.85 | 18.81 | 22.99 |
| 64 MiB | 25.76 | 18.97 | 19.36 | 21.31 |
| 2 GiB − 1 B | 25.09 | 18.58 | 18.64 | 19.43 |
| 2 GiB | 24.97 | 18.58 | 18.73 | 19.82 |
| 2 GiB + 1 B | 25.01 | 18.64 | 18.85 | 19.71 |

Column headings link to the per-size averages for byte-aligned types. The [16-byte](benchmarks/align16/) and [32-byte](benchmarks/align32/) type alignment results use offsets that preserve the declared alignment.

All four drivers ran sequentially on logical CPU 8 under Debian GNU/Linux (forky/sid) with glibc 2.44. DMD 2.114.0 used `-O -inline -mcpu=native` and GCC 16.2.0 used `-std=c11 -O3 -march=native`.

The recorded results use the first measured pass for every case. Measurements from 15.5 through 31 MiB come from December 26, 2026. The remaining sizes use the December 25 measurements, where the copy implementation was unchanged.

## How to run

From the repository root, use the [test runner](test-all.d) with `--range=FIRST:LAST` to select an **inclusive range in bytes**. These commands preview and then run every size from 1 B through 1 KiB.

```sh
dmd -run test-all.d --range=1:1024 --dry-run
dmd -run test-all.d --range=1:1024
```

This range covers 1,024 byte-aligned sizes, 64 multiples of 16 and 32 multiples of 32 for the aligned builds. Across four drivers and 16 offset pairs, that gives **71,680 measurements**. Each range has its own output directory, such as `benchmarks/local/1-1024/`. Repeating the same range replaces its files.

Above 1 KiB, a range selects the [compiled sample sizes](benchmarks/sizes.d) within its bounds. The runner skips type alignments with no matching sizes. Omitting `--range` runs the full suite of 1,293 size and alignment combinations (82,752 measurements) and writes to `benchmarks/local/`. The largest case uses just over **6 GiB of RAM** for the source, destination and reference data.

The runner requires DMD and GCC. It runs the D unit tests, builds the four native drivers and runs each driver **once per type alignment**, one at a time. It prints each command and saves it in `commands.txt`. It checks every driver's output against the selected sizes for that alignment.

The output directory contains the executables, one two-column file per driver (size in bytes and mean GB/s) and the interactive `comparison.html` for byte-aligned structs. The same pass saves the 16 individual rates for each byte-aligned size in `offsets/`. The `align16/` and `align32/` subdirectories hold the per-size averages for the other type alignments. The runner leaves the recorded results linked above unchanged. Use `--no-plot` to skip the chart.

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

The four byte-aligned drivers cover **1,106 sizes** each. They measure every size from 1 to 1,024 bytes, every larger power of two through 2 GiB, and additional sizes around implementation boundaries. These include the changes in store and prefetch strategy from 16.125 to 30 MiB. Samples around the previous 17, 20 and 24 MiB cutoffs remain for comparison. The D drivers split the two largest structs into two fields to stay within DMD's limit of `int.max` bytes per static array.

Use `average` to combine all 16 pairs of source and destination offsets of 0, 1, 32 and 63 bytes from a 64-byte boundary. Omit it to print a row per offset pair. All four drivers accept `--range=FIRST:LAST` in either mode. To time one compiled size, give its byte count after `average`.

```sh
./test-memcpyd average --range=1:1024
./test-gcc --range=255:257
./test-memcpyd average 8192
./test-memcpyd average 17825791    # 17 MiB minus one byte
./test-memcpyd average 17825792    # 17 MiB
./test-memcpyd average 2147483648  # 2 GiB
```

### Plotting results

[plot.d](plot.d) uses the D standard library to generate a standalone HTML file with the data, styles and JavaScript embedded. Series names come from the benchmark headers. The default output is `comparison.html`. Use `--output=-` for standard output.

To regenerate the interactive plot from the recorded measurements, run the following command.

```sh
base=benchmarks/linux-ryzen-9-7900x
dmd -run plot.d --title="Cold-memory copy throughput   ·   AMD Ryzen 9 7900X   ·   Native builds" \
    --offsets=benchmarks/offsets --output=images/linux-ryzen-9-7900x.html \
    "$base-memcpy.txt" "$base-memcpyd.txt" "$base-gcc.txt" "$base-dmd.txt"
```

The `--offsets` directory must contain one matching file per series with the same filename, sizes and 16 rows per size. Omit this option to plot the per-size averages as lines.

For a single driver, omit `average` to preserve the offset measurements. The plot groups rows of the same size and draws the minimum and maximum. A single measurement at a size gives identical bounds.

The HTML table identifies pairs for complete groups of 16 rows. Keep the driver’s row order. Each destination offset is fixed while the source cycles through all four offsets. The default offsets are 0, 1, 32 and 63 bytes. When plotting raw data from a `BenchmarkAlign16` or `BenchmarkAlign32` build, pass `--alignment=16` or `--alignment=32` to `plot.d` to use that build’s offsets.

```sh
./test-memcpy > memcpy.txt
dmd -run plot.d memcpy.txt
```

To save both the per-size averages and the underlying offset measurements in one pass, use `./test-memcpy average --offsets=pairs.txt > averages.txt`. All four drivers accept this option.

### How the benchmark keeps memory cold

Each driver starts each batch with **cold source and destination buffers**. The benchmark uses [`CLFLUSH`](https://cdrdv2-public.intel.com/814198/248966-Optimization-Reference-Manual-V1-049.pdf#page=338) on every cache line that overlaps either buffer. This evicts data left in cache by initialization, verification or earlier copies. Flushing the destination matters because a cached line can make a write cheaper.

The benchmark [orders the flushes with `MFENCE`](https://www.amd.com/content/dam/amd/en/documents/processor-tech-docs/programmer-references/24594.pdf#page=186). It waits for pending writes before eviction so they cannot refill a flushed line, then waits for eviction to finish before starting the timer.

Each copy in a batch uses a separate pair of buffers. A batch holds up to 256 pairs and up to 1 MiB of payload per side, or one pair when a single object exceeds 1 MiB. A spare cache line between buffers and a shuffled access order reduce hardware prefetching of upcoming copies. The CPU can still prefetch data during a copy, especially for large buffers.

Before timing each offset pair, the drivers fill the source from the same nonzero reference pattern and clear the destination. After timing, they compare both buffers against the reference. This catches skipped bytes and reversed copies even when the source and destination end up equal.

The 200 ms budget per implementation and offset pair includes cache preparation. Throughput counts only the payload bytes and the time spent copying, including a final `MFENCE` to wait for buffered stores. Batching spreads the cost of reading the clock and waiting for stores across multiple copies.

### Type alignment

The runner also measures structs declared with 16-byte and 32-byte alignment. A byte-aligned type at a 32-byte address still compiles with `T.alignof == 1`, so pointer offsets alone cannot exercise every AVX loop prefix. The two extra builds measure 110 and 77 sizes respectively. They include every multiple of the declared alignment through 1 KiB and the nearest valid sizes below and above 2 KiB, 16 MiB, 17 MiB, 20 MiB, 24 MiB, 28 MiB and 30 MiB. Offsets are 0, 1, 2 and 3 times the declared alignment.

For individual builds, add `-version=BenchmarkAlign16` or `-version=BenchmarkAlign32` to the DMD command and `-DBenchmarkAlign16` or `-DBenchmarkAlign32` to GCC.

### Unit tests

```sh
dmd -unittest -main -run benchmarks/sizes.d
dmd -mcpu=native -unittest -main -run memcpyd.d
dmd -mcpu=native -unittest memcpyd.d -run test-memcpyd.d
dmd -mcpu=native -unittest -run test-memcpy.d
dmd -mcpu=native -unittest -run test-dmd.d
dmd -unittest -run plot.d
```
