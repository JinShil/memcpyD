/// Measure one copy operation with cold source and destination buffers.
module benchmarks.cold;

/// Each D driver instantiates this harness locally so the compiler can inline
/// the operation in the timed loop and specialize it for each struct size.
mixin template ColdBenchmark(alias copy, string label = __traits(identifier, copy))
{
    import core.stdc.stdlib : free, malloc;
    import core.stdc.string : memcmp, memcpy, memset;
    import core.time : msecs;
    import std.datetime.stopwatch : AutoStart, StopWatch;
    import std.exception : enforce;
    import std.random : randomShuffle;
    import std.stdio : stdout, writeln;

    // With 16-byte alignment, a buffer can start halfway between 32-byte boundaries.
    version (BenchmarkAlign16) enum benchmarkAlignment = 16;
    // With 32-byte alignment, every offset used by test() preserves AVX alignment.
    else version (BenchmarkAlign32) enum benchmarkAlignment = 32;
    // The default allows test() to place a struct at any byte offset.
    else enum benchmarkAlignment = 1;

    /// Give each payload size its own type so the operation knows T.sizeof.
    align(benchmarkAlignment) struct S(size_t Size)
    {
        // DMD limits each static array to int.max bytes. Two fields let
        // the real struct assignment and memcpyD cross the 2 GiB boundary.
        static if (Size <= int.max)
            ubyte[Size] x;
        else
        {
            ubyte[Size / 2] first;
            ubyte[Size - Size / 2] second;
        }
    }

    private enum size_t cacheLineBytes = 64;

    // Both the buffer spacing and the flush loop depend on the cache line size.
    // Fail before benchmarking if the CPU cannot evict the lines as expected.
    shared static this()
    {
        uint features, info;
        asm
        {
            mov EAX, 1;
            cpuid;
            mov features, EDX;
            mov info, EBX;
        }
        // CPUID leaf 1 reports CLFLUSH support in EDX bit 19 and the number
        // of 8-byte units per flushed line in EBX bits 8 through 15.
        enforce((features & (1 << 19)) && ((info >> 8) & 0xff) * 8 == cacheLineBytes,
                "The cold-memory benchmark requires CLFLUSH with 64-byte cache lines");
    }

    /// Round the start down, but keep the original end so an unaligned copy
    /// includes both its first and last partial cache lines.
    private auto cacheLines(size_t start, size_t bytes)
    {
        import std.range : iota;

        return iota(start & ~(cacheLineBytes - 1), start + bytes, cacheLineBytes);
    }

    /// CLFLUSH writes back dirty data and invalidates the entire line
    /// throughout the cache hierarchy without changing its contents.
    private void flushLines(const(void)* address, size_t bytes)
    {
        foreach (line; cacheLines(cast(size_t)address, bytes))
            asm
            {
                mov RAX, line;
                clflush [RAX];
            }
    }

    // Keep inline assembly out of benchmark() so DMD can optimize the copy loop.
    private void memoryFence()
    {
        asm { mfence; }
    }

    private struct CopyPair(T)
    {
        T* dst;
        T* src;
    }

    /// Measure cold copies in decimal GB/s. Each pair owns distinct cache lines
    /// and is used only once between flushes.
    private double benchmark(T, alias f)(CopyPair!T[] pairs, const(ubyte)* originals)
    {
        // Each pair starts with a known source and a cleared destination.
        // A reversed copy must fail even if it leaves both buffers equal.
        foreach (i, pair; pairs)
        {
            memcpy(pair.src, originals + i * T.sizeof, T.sizeof);
            memset(pair.dst, 0, T.sizeof);
        }

        ulong bytesCopied;
        StopWatch copies;
        // Drain initialization stores before eviction so they cannot refill a
        // flushed line. The fence at the end of each batch drains later stores.
        memoryFence();
        auto budget = StopWatch(AutoStart.yes);
        do
        {
            // Initialization and previous copies warm the data.
            // Flush both operands before every batch.
            // A cached destination would save the cost of acquiring it for writing.
            foreach (ref pair; pairs)
            {
                flushLines(pair.src, T.sizeof);
                flushLines(pair.dst, T.sizeof);
            }
            // Finish all evictions before starting the timer or accessing any payload.
            memoryFence();

            copies.start();
            foreach (ref pair; pairs)
                f(*pair.dst, *pair.src);
            // Wait for the last writes so their cost stays inside the timed batch.
            memoryFence();
            copies.stop();
            bytesCopied += pairs.length * T.sizeof;
        }
        while (budget.peek() < msecs(200));

        foreach (i, pair; pairs)
        {
            const expected = originals + i * T.sizeof;
            enforce(memcmp(pair.src, expected, T.sizeof) == 0, __traits(identifier, f) ~ " modified the source");
            enforce(memcmp(pair.dst, expected, T.sizeof) == 0, __traits(identifier, f) ~ " copied incorrect data");
        }
        // Bytes per nanosecond equal decimal GB/s. Eviction time is excluded.
        return cast(double)bytesCopied / copies.peek().total!"nsecs";
    }

    /// Generate the reference data once per size outside the timed loop.
    /// Write a word at a time so multi-GiB cases need no per-byte RNG calls.
    /// Set the low bit of each byte to distinguish it from an unwritten zero.
    private void init(ubyte* data, size_t bytes)
    {
        enum step = 0x9E3779B97F4A7C15UL;
        foreach (i; 0 .. bytes / ulong.sizeof)
            (cast(ulong*)data)[i] = (i + 1) * step | 0x0101010101010101UL;
        foreach (i; bytes & ~size_t(7) .. bytes)
            data[i] = cast(ubyte)(i | 1);
    }

    /// Keep at least one pair when one object exceeds the usual batch budget.
    private size_t batchSize(size_t bytes)
    {
        import std.algorithm : min, max;
        return max(1, min(256, (1 << 20) / bytes));
    }

    /// Print one averaged row per size when enabled, or one row per offset pair otherwise.
    bool average;

    /// Measure the operation at all 16 source and destination offset pairs.
    void test(T)()
    {
        // When T requires only byte alignment, any starting offset is valid.
        // Compare starts on 32-byte boundaries (0 and 32) with starts one byte
        // past a boundary (1) or one byte before it (63).
        static if (T.alignof == 1)
            enum offsets = [0, 1, 32, 63];
        // If T requires stricter alignment, offsets 1 and 63 would violate it.
        // Multiples of T.alignof give us four valid starting addresses.
        else
            enum offsets = [0, T.alignof, 2 * T.alignof, 3 * T.alignof];
        enum alignments = offsets.length * offsets.length;

        // Give each copy its own lines even at the largest offset. Leave a
        // spare line so fetching a neighboring line cannot warm the next slot.
        enum slot = T.sizeof + offsets[$ - 1] + cacheLineBytes;
        enum stride = (slot + cacheLineBytes - 1) & ~(cacheLineBytes - 1);
        enum count = batchSize(T.sizeof);
        enum span = count * stride;
        // Use raw storage so neither a padded slot nor a batch needs a
        // giant static array. Release it before moving to the next size.
        auto storage = malloc(3 * span + cacheLineBytes - 1);
        enforce(storage !is null, "Insufficient memory for benchmark buffers");
        scope (exit) free(storage);
        auto dst = cast(ubyte*)((cast(size_t)storage + cacheLineBytes - 1) & ~(cacheLineBytes - 1));
        auto src = dst + span;
        auto originals = src + span;
        static if (is(T == struct))
            init(originals, count * T.sizeof);
        else
        {
            // Optional scalar benchmarks need valid bool and floating-point values.
            memset(originals, 0, count * T.sizeof);
            foreach (i; 0 .. count)
                (cast(T*)originals)[i] = cast(T)(i % 127 + 1);
        }
        CopyPair!T[count] pairs;

        double totalGBperSec = 0.0;
        // Hold the destination offset fixed for each group of four measurements.
        foreach (dstOffset; offsets)
        {
            // Try every source offset independently, including mismatched alignments.
            foreach (srcOffset; offsets)
            {
                foreach (i, ref pair; pairs)
                {
                    pair.dst = cast(T*)(dst + i * stride + dstOffset);
                    pair.src = cast(T*)(src + i * stride + srcOffset);
                }
                // A regular stride can trigger hardware prefetch of later pairs.
                randomShuffle(pairs[]);
                const GBperSec = benchmark!(T, copy)(pairs[], originals);

                // When averaging is requested, sum the rates so each offset
                // pair has equal weight even if the batch counts differ.
                if (average)
                    totalGBperSec += GBperSec;
                // With averaging off, report each pair to show the effect of offsets.
                else
                {
                    writeln(T.sizeof, " ", GBperSec);
                    stdout.flush();
                }
            }
        }

        // Only average mode defers output until all pairs have contributed.
        // This gives benchmarks/best.d the single row it expects for each size.
        if (average)
        {
            writeln(T.sizeof, " ", totalGBperSec / alignments);
            stdout.flush();
        }
    }

    void runBenchmarks(string[] args)
    {
        import std.conv : to;

        average = args.length >= 2;
        // Allow a single size to be checked without rerunning the entire sweep.
        enforce(args.length <= 3, "Usage: driver [average [bytes]]");
        const requested = args.length == 3 ? args[2].to!size_t : 0;
        bool measured;
        void measure(size_t n)()
        {
            static assert(S!n.alignof == benchmarkAlignment && S!n.sizeof == n);
            if (args.length < 3 || n == requested)
            {
                test!(S!n);
                measured = true;
            }
        }

        writeln("size(bytes) ", label, "(GB/s)");
        stdout.flush();

        // Keep these cases in sync with test-gcc.c. Every length must
        // match the actual object size, including for the aligned builds.
        enum MiB = 1UL << 20;
        enum stream = 24 * MiB;
        enum rep = 1UL << 31;
        static if (benchmarkAlignment > 1)
        {
            // Explicit type alignment selects different AVX loop prefixes.
            enum a = benchmarkAlignment;
            enum sizes = [32, 64, 96, 128, 256, 256 + a, 1024 - a, 1024,
                          1040, 1056, 1152, 2048, 4096, stream - a, stream, stream + a];
        }
        else
        {
            // Include every small scalar/vector tail and the aligned fast
            // paths at 64 and 96 bytes, then sample longer unrolled copies.
            static foreach (i; 1 .. 129)
                measure!i();
            enum sizes = [
                129, 132, 137, 159, 160, 192, 224, 255, 256,
                // The first loop, all partial vector widths, and a loop carry.
                257, 258, 260, 264, 272, 273, 287, 288, 383, 384, 385, 511, 512, 513,
                // Destination alignment starts at 1 KiB.
                1023, 1024, 1025, 1055, 1056, 1057, 1151, 1152, 1153,
                2048, 4096, 8192, 16384, 32768, 65536, 131072, 262144, 524288,
                MiB, 2 * MiB, 4 * MiB, 8 * MiB, 16 * MiB, 18 * MiB, 20 * MiB,
                // Detect the streaming transition and exercise its 256-byte tail.
                stream - 1, stream, stream + 1, stream + 63, stream + 255,
                stream + 256, stream + 257, 28 * MiB, 32 * MiB, 64 * MiB,
                128 * MiB, 256 * MiB, 512 * MiB, 1024 * MiB,
                // The signed AVX offset limit and the REP MOVSB fallback.
                rep - 1, rep, rep + 1
            ];
        }
        static foreach (n; sizes)
            static if (n % benchmarkAlignment == 0)
                measure!n();
        enforce(measured, "Requested size is not included in this build");
    }
}
