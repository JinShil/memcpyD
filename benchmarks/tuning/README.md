# Choosing a copy on the Ryzen 9 7900X

[Per-offset throughput](linux-ryzen-9-7900x-tuning.csv) records the final comparison on logical CPU 8 with DMD 2.114.0 and `-O -inline -mcpu=native`. Each row fixes the workload, type alignment, byte count and both pointer offsets. All throughput columns are decimal GB/s. A blank means the candidate was omitted for that case. `highest` names the largest measured median, including ties.

| Column | Operation |
| --- | --- |
| `previous` | The starting implementation, commit `0871853` with the working tree's 17 MiB streaming cutoff |
| `memcpyD` | The implementation used for both workloads |
| `streamingAVX` | Benchmark-only AVX streaming loop from 2 KiB up to but excluding 30 MiB |
| `blocks` | Unrolled unaligned transfers of up to 16 bytes |
| `plainAVX` | Previous AVX helper with no alignment prefix |
| `cachedAVX` | Previous cached AVX loop forced from 16 through 64 MiB, choosing its prefix from the type alignment |
| `repMovsb` | Direct `memcpyDRepMovsb` call. At 2 GiB and above this is already the previous implementation. |

The comparison covered 476 combinations of size and type alignment. It used the main benchmark's size lists at alignments 1, 16 and 32 and sampled 2, 4, 8 and 64 as well. `dst` and `src` are offsets in bytes from separate 64-byte-aligned slots. Each size and type had 16 offset pairs.

## Measurement

For each pair, the implementations ran in shuffled order on the same buffers for three rounds. The table reports each implementation's median over those rounds. The source contained a nonzero pattern. After each candidate the probe compared both buffers against an independent reference. Timing included a final memory fence and excluded setup, cache flushing and verification.

* **Cold** covers 7,616 combinations. The probe flushed every line of both buffers before each batch. It used up to 256 pairs and up to 1 MiB of data per side, with at least one pair for larger copies. The budget was 3 ms per candidate and offset pair per round, with at least one complete batch.
* **Reuse** covers the same 7,616 combinations. The probe copied the same buffers repeatedly without flushing, with up to 256 pairs and 8 KiB of payload per side or a single larger pair. The budget was 0.6 ms per candidate and offset pair per round below 1 MiB and 12 ms from 1 MiB. Each candidate ran at least twice, even if a single copy exceeded the budget. Reusing buffers does not guarantee they fit in cache.

These short comparisons let us test alternatives under matched conditions. The four main benchmark drivers measure each of the 16 offset pairs once per size and type alignment. The [interactive plot](../../images/linux-ryzen-9-7900x.html) shows the range across those pairs for byte-aligned types. The [main results table](../../README.md#cold-memory-results) reports their mean, which can differ from the mean of the 16 per-offset medians in the tuning data.

## Selection

The dispatch uses size, actual address alignment, declared type alignment and buffer spacing. It takes the same path for both workloads. Selecting an implementation from the fastest observed cell alone would often select on measurement noise. At many sizes two columns compile to the same instructions. The code uses a common path for neighboring sizes when the measurements were close.

For each size and type alignment, we averaged each candidate's 16 offset medians. The table counts how often `memcpyD` reached at least 97% of the fastest candidate's average, including the forced streaming and cached controls. The 3% band describes the measured differences and has no statistical confidence level.

| Workload | Within 3% of the fastest candidate |
| --- | ---: |
| Reuse | 457 of 476 |
| Cold | 319 of 476 |

The run covered 15,232 cases. From 16 MiB up to 30 MiB, `memcpyD` beat the `previous` column in 35 of 38 byte-aligned sizes with reuse (median +21.3%) and 8 of 38 with cold buffers (median −4.9%). At 30 MiB and above, it won at all 15 byte-aligned sizes for both workloads, with median gains of 2.1% cold and 0.8% with reuse. That comparison includes other changes since commit `0871853`. The [matched comparison](#comparing-the-store-policies) isolates the store policy.

Earlier sweeps also compared 8-byte scalar moves, overlapping vector tails, aligning the source or destination, loop bodies of 64–512 bytes, cached and streaming stores, 256- and 512-bit vectors, interleaved page copies and different prefetch distances. The final comparison keeps representative alternatives as benchmark controls.

* At 57–60 bytes, replacing the two scalar tail moves with one overlapping 16-byte move improved both workloads. For aligned multiples of 32, inline assignments continued to help repeated copies up to 320 bytes.
* Some small-copy winners changed with the pointer offsets. In a five-round check of cold, 4-byte-aligned 56 B structs, `plainAVX` beat the inline path by 4.5% at offsets 0, 4, 8 and 12. It fell behind by 0.9% at offsets 0, 20, 32 and 60. The inline path won for reuse with both sets of offsets.
* For byte-aligned 4 KiB copies, cached stores reached 154.36 GB/s with reuse and 10.22 GB/s with cold buffers. Streaming stores reached 19.81 and 12.28 GB/s respectively. Near the L3 capacity limit, combining both loops improved reuse over switching the entire copy to streaming.
* Varying the spacing while holding size fixed exposed slow forward streaming when the destination lay just ahead of the source modulo 2 MiB. Reversing the batch order avoids that stall. The 32 MiB − 256 B benchmark exercises this case. For large copies, 4 KiB of read-ahead helped at most spacings, but often hurt near multiples of 32 MiB.

These choices reflect this processor, compiler, memory layout and workload. Results can change with other cache sizes, CPU features or system load.

## Store selection around 17 MiB

The earlier implementation used cached stores below 17 MiB and streamed the entire copy starting at 17 MiB. The cold benchmark flushes both buffers, which favors streaming on both sides of that cutoff. The jump in the chart came from changing loops. A second implementation interpolated between them from 16 to 20 MiB. Both are controls in the current comparison.

The selection favors repeated copies and immediate reads of the destination. A fixed-size type gives the compiler no information about which workload will occur. We compared the same code on all four workloads, including cold copies, and applied no penalty for a jump in throughput. The measurements do not estimate how often each workload occurs in applications.

### Selecting a prefix

Initial trials compared whole-buffer loops, streaming the front or back, interleaving cached and non-temporal stores within a loop, and different prefetch distances. Keeping the stores in separate regions performed better than interleaving them. For the [fixed-prefix comparison](linux-ryzen-9-7900x-prefixes.csv), we varied the length passed to `copyStreaming` and used `copyAVX` on the remainder with a source prefetch distance of either zero or 8 KiB. Each row averages three-round medians over the 16 offset pairs, in GB/s. We shuffled the candidates on the same buffers. Each cold round timed five copies, flushing before each. Each reuse round warmed up with three copies and timed another 23. The read workloads sampled one byte per destination cache line after each copy.

At 17 MiB with byte alignment, a 4 MiB prefix without prefetch reached 45.01 GB/s on repeated copies. A 2 MiB prefix with prefetch reached 41.99 GB/s there, but led when the copy was followed by a read. It reached 31.54 versus 28.30 GB/s on reused buffers and 20.24 versus 17.40 GB/s on cold buffers. Cold copy alone reached 25.33 versus 23.48 GB/s. This is why the selection uses a 2 MiB prefix at 17 MiB. No single candidate won every workload.

### Comparing the store policies

The [matched measurements](linux-ryzen-9-7900x-transition.csv) use different timing budgets from the prefix trials. Each column uses the same buffers in shuffled order.

| Column | Store policy |
| --- | --- |
| `cachedAVX` | The current 256-byte cached loop without software prefetch |
| `streamingAVX` | Full streaming, including below 30 MiB |
| `ramp` | Earlier 16–20 MiB interpolation, with a streaming prefix of five times the excess over 16 MiB rounded down to 64 KiB |
| `memcpyD` | Current production selection |
| `prefetchedAVX` | The cached loop with a 2 KiB source prefetch, continued from 30 MiB to check the cutoff |

The driver ran five shuffled rounds at each of 16 offset pairs for 74 combinations of size and type alignment. Each rate is the median of five rounds. The four workloads covered 4,736 combinations.

* `cold` flushed the source and destination before each copy. The 25 ms budget per method and round included flushing. The throughput measurement excluded it.
* `reuse` warmed the buffers with three copies and then repeated the copy for 12 ms.
* `coldRead` and `reuseRead` added an immediate read of one byte every 64 bytes of the destination. These rates divide the copy size by the time for both operations. The checksum keeps the reads observable.

The table compares `memcpyD` with the previous formula (`ramp`). Each change is calculated from the two methods' averages over the 16 offset medians. Each size and type alignment counts once. The final column counts positive changes across the 62 cases from 16 MiB up to 30 MiB.

| Workload | 16 to <17 MiB | 17 to <21 MiB | 21 to <30 MiB | 16 to <30 MiB | Cases improved |
| --- | ---: | ---: | ---: | ---: | ---: |
| Cold | −0.9% | −3.4% | −11.1% | −6.4% | 1 of 62 |
| Reuse | +2.3% | +17.7% | +21.1% | +13.2% | 55 of 62 |
| Cold, then read | −1.1% | +5.3% | +9.6% | +6.8% | 54 of 62 |
| Reuse, then read | +6.8% | +20.3% | +62.6% | +29.9% | 58 of 62 |

Against the older 17 MiB cutoff, the median changes over those 62 cases were −7.1% cold, +25.9% with reuse, +9.0% cold followed by a read and +41.4% with reuse followed by a read. Use `cachedAVX` below 17 MiB and `streamingAVX` from 17 MiB for that comparison.

Across all 74 cases, `memcpyD` came within 3% of the fastest candidate in 72 cases with reuse, 8 cold, 66 cold followed by a read and 60 with reuse followed by a read. Full streaming led most cold copy-only cases. When the program rereads the destination, the cost of retrieving the streamed lines often outweighs that gain.

* At 16 MiB the plain cached loop won with reuse at all three type alignments in the initial trials. Keeping that loop gave the final build 56.87 GB/s for byte alignment, versus 50.81 GB/s with the previous formula.
* At 24 MiB the prefetched cached loop reached 40.22 GB/s with reuse and 31.54 GB/s with reuse followed by a read. Full streaming reached 31.71 and 19.35 GB/s respectively. For cold copies alone, full streaming led 26.88 to 24.45 GB/s.
* At 30 MiB full streaming reached 26.87 GB/s cold and 30.88 GB/s with reuse, versus 23.53 and 30.04 GB/s with the prefetched cached loop. Reading the destination after each repeated copy still favored the prefetched loop, 26.06 versus 18.62 GB/s. By 31 MiB the prefetched loop had dropped to 26.93 GB/s on repeated copies alone while full streaming reached 31.02 GB/s.

### Repeating the transition comparison

Extract the current module without its declaration or tests so the benchmark can call the private cached loop. The production code requires no benchmark options.

```sh
mkdir -p benchmarks/local
sed '/^module memcpyd;/d; /^\/\/ Unit tests/,$d' memcpyd.d > benchmarks/local/current.inc
dmd -O -inline -mcpu=native -version=CompareTransition -Jbenchmarks/local \
    -of=benchmarks/local/transition benchmarks/tuning/compare.d memcpyd.d
taskset -c 8 benchmarks/local/transition > benchmarks/local/transition.csv
```

## AVX and AVX-512

The `previous` column above changes several things at once. To isolate vector width, the [AVX-512 experiment](avx512.d) uses the same 128-byte loop as the production streaming path. Two 64-byte loads and stores replace four 32-byte loads and stores. Both loops use the same prefix, tail, direction, 4 KiB prefetch policy and store fence. The driver checks CPU and OS support once before timing. Disassembly confirmed matching instructions outside the vector transfers for all 60 distinct sizes.

The [width comparison](linux-ryzen-9-7900x-widths.csv) predates the additional samples from 15.5 through 31 MiB. It covers 112 size and type alignment combinations from 2 KiB through 2 GiB + 1 B. The driver ran both streaming loops on the same buffers for six rounds at each of 16 offset pairs, alternating which ran first. The current driver follows the expanded size lists and forces a 128-byte AVX streaming loop below 30 MiB, so both widths still use the same store policy.

| Cases on the Ryzen 9 7900X | AVX-512 wins, cold | Median change, cold | AVX-512 wins, reuse | Median change, reuse |
| --- | ---: | ---: | ---: | ---: |
| Previous AVX-512 range in the main suite | 13 of 44 | −0.61% | 19 of 44 | −0.08% |
| All streaming cases | 22 of 112 | −1.20% | 54 of 112 | −0.004% |

The first row includes alignments 1, 16 and 32 from 17 MiB up to, but excluding, 2 GiB. The second includes all seven alignments. Each throughput is the mean of the 16 per-offset medians in GB/s. The percentage change is `100 × (AVX-512 / AVX − 1)`. The table gives the median of these changes, weighting each size and alignment equally.

A win counts any positive difference. Of the 44 cold cases in the first row, 6 favored AVX-512 by more than 1%, 20 favored AVX by more than 1% and 18 were within 1%. With reuse, 36 were within 1% and all 8 larger differences favored AVX. The 1% band describes the size of the differences.

In the CSV, `avx512_rounds_won` counts rounds in which AVX-512 had the higher mean over the offsets. `paired_median_pct` gives the median of the 96 individual paired percentage changes for that row. Both copies passed verification in all 21,504 paired trials.

### Checking the batch size and buffer spacing

The [eight-round follow-up](linux-ryzen-9-7900x-batches.csv) ran each width with both 128-byte and 256-byte loop bodies, rotating the four candidates through all timing positions. At 256 bytes per iteration, AVX led in all 32 cold cases. The median change for AVX-512 was −1.86% for cold copies and −0.04% for reuse.

The largest cold win in the previous AVX-512 range, +2.59% at 24 MiB − 1 B with byte alignment, became −0.29% in the follow-up with the same 128-byte loop body. At 17 MiB, changing the spacing between buffers also changed the winner. The four additional tests used offsets 0, 7, 32 and 55 for both pointers. The `gap` column is the distance in bytes from the destination slot to the source slot before adding those offsets.

| Slot spacing at 17 MiB | Direction | Prefetch | Cold AVX-512 change, 128-byte loop |
| --- | --- | --- | ---: |
| 32 MiB − 2 KiB | Backward | Off | −1.47% |
| 32 MiB + 4 KiB | Forward | Off | −2.79% |
| 34 MiB − 2 KiB | Backward | On | +1.75% |
| 34 MiB + 4 KiB | Forward | On | +3.63% |

The results favor keeping AVX as the general streaming path on this CPU. The benchmark retains both implementations for testing elsewhere.

### Repeating the width tests

These commands produce one raw row per round and offset pair. They need DMD, the recorded size lists and an AVX-512F host with OS support for ZMM registers. Run from the repository root and choose an available logical CPU.

```sh
mkdir -p benchmarks/local
for test in CompareWidths CompareBatches; do
    dmd -O -inline -mcpu=native -version="$test" -Jbenchmarks \
        -of="benchmarks/local/$test" benchmarks/tuning/compare.d benchmarks/tuning/avx512.d memcpyd.d
    taskset -c 8 "benchmarks/local/$test" > "benchmarks/local/$test.csv"
done
```

## Earlier cutoff measurements

The previous AVX-512 implementation originally switched to streaming stores at 24 MiB. Lowering that cutoff to 17 MiB improved cold copies in the gap between the two thresholds. These earlier figures are medians of three `test-memcpyd average` runs on CPU 8 with the same DMD flags. They explain why the `previous` column uses the 17 MiB cutoff.

| Copy size | 24 MiB cutoff | 17 MiB cutoff |
| --- | ---: | ---: |
| 17 MiB | 22.77 GB/s | 25.19 GB/s |
| 24 MiB − 1 B | 20.47 GB/s | 25.47 GB/s |

## Repeating the comparison

The [comparison driver](compare.d) keeps the previous module's private helpers and the [benchmark streaming loop](avx512.d) available as controls. From the repository root, extract the old implementation and use the 17 MiB threshold that was in the working tree. DMD reads the size lists from the three recorded `memcpyD` result files. The driver requires an AVX-capable x86-64 Linux target with CLFLUSH and 64-byte cache lines. The previous implementation checks for AVX-512 at runtime.

```sh
mkdir -p benchmarks/local
git show 0871853:memcpyd.d | sed '/^module memcpyd;/d; /^\/\/ Unit tests/,$d; s/streamingThreshold = 24 /streamingThreshold = 17 /' > benchmarks/local/previous.inc
dmd -O -inline -mcpu=native -Jbenchmarks/local -Jbenchmarks \
    -of=benchmarks/local/compare benchmarks/tuning/compare.d memcpyd.d
taskset -c 8 benchmarks/local/compare > benchmarks/local/tuning.csv
```

Use an available logical CPU on your machine. Run this separately from the main benchmark to avoid competing for memory bandwidth.
