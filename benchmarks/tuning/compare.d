/// Replay the per-offset comparison described in README.md on x86-64 Linux.
module compare;

import core.stdc.stdlib : aligned_alloc, free;
import core.stdc.string : memcmp, memcpy, memset;
import core.sys.posix.time : CLOCK_MONOTONIC, clock_gettime, timespec;
import std.algorithm : max, min, sort;
import std.conv : to;
import std.exception : enforce;
import std.random : Random, randomShuffle;
import std.stdio : stdout, write, writeln;
import std.string : split, splitLines;
import benchmarks.tuning.avx512 : copyStreamingAVX;
import memcpyd : updated = memcpyD;

version (CompareBatches) version = CompareWidths;
version (CompareTransition)
{
    // Compile the exact 256-byte cached loop as a control. The older
    // implementation in previous.inc used a different unroll factor.
    mixin(import("current.inc"));
    version (D_AVX) {}
    else static assert(false, "Build CompareTransition with -mcpu=native on an AVX host");
    private enum Method { cachedAVX, current, streamingAVX, ramp, prefetchedAVX }
    private enum labels = ["cachedAVX", "memcpyD", "streamingAVX", "ramp", "prefetchedAVX"];
    private enum rounds = 5;

    // Continue the cached, prefetched loop past the full-stream cutoff
    // so the two alternatives can be compared on both sides of it.
    private void prefetched(T)(ref T dst, const ref T src)
    {
        enum prefix = T.alignof >= 32 ? 0 : T.alignof >= 16 ? 16 : 32;
        copyAVX!(T.sizeof, prefix, 2048)(&dst, &src);
    }

    // Reproduce the former 16–20 MiB policy on the same buffers as the
    // production copy. Its cached suffix prefetched the source 8 KiB ahead.
    private void ramp(T)(ref T dst, const ref T src)
    {
        static if (T.sizeof < 16 * MiB)
            cached(dst, src);
        else static if (T.sizeof >= 20 * MiB)
            copyStreaming!(T.sizeof)(&dst, &src);
        else
        {
            enum prefix = T.alignof >= 32 ? 0 : T.alignof >= 16 ? 16 : 32;
            enum chunk = 64 * 1024;
            enum streamed = (T.sizeof - 16 * MiB) * 5 / chunk * chunk;
            static if (streamed)
                copyStreaming!streamed(&dst, &src);
            copyAVX!(T.sizeof - streamed, prefix, 8192)(
                cast(ubyte*)&dst + streamed, cast(const(ubyte)*)&src + streamed);
        }
    }

    private bool readAfter;
    private ulong checksum;
    private ulong consume(const(ubyte)* data, size_t n)
    {
        pragma(inline, false);
        ulong total = 0;
        for (size_t i = 0; i < n; i += 64)
            total += data[i];
        return total;
    }
}
else version (CompareWidths)
{
    import benchmarks.tuning.avx512 : copy512, supports512;

    // A baseline build would compare the REP MOVSB fallback to AVX-512.
    version (D_AVX) {}
    else static assert(false, "Build CompareWidths with -mcpu=native on an AVX-512 host");

    version (CompareBatches)
    {
        import benchmarks.tuning.avx512 : copyWideY, copyWideZ;
        private enum Method { avx, avx512, avxWide, avx512Wide }
        private enum labels = ["avx", "avx512", "avxWide", "avx512Wide"];
        private enum order = [0, 1, 3, 2];
        private enum rounds = 8;
    }
    else
    {
        private enum Method { avx, avx512 }
        private enum labels = ["avx", "avx512"];
        private enum order = [0, 1];
        private enum rounds = 6;
    }
    private enum minimum = 2048;
}
else
{
    // The old module includes the private helpers used as controls. Compile
    // them here so production builds need no benchmark switches or exports.
    mixin(import("previous.inc"));

    private enum Method { previous, current, streamingAVX, blocks, plainAVX, cachedAVX, repMovsb }
    private enum labels = ["previous", "memcpyD", "streamingAVX", "blocks", "plainAVX", "cachedAVX", "repMovsb"];
    private enum rounds = 3;
    private enum minimum = 1;

    private void plain(T)(ref T dst, const ref T src)
    {
        copyAVX!(T.sizeof, 0)(&dst, &src);
    }
}

private void cached(T)(ref T dst, const ref T src)
{
    enum prefix = T.alignof >= 32 ? 0 : T.alignof >= 16 ? 16 : 32;
    copyAVX!(T.sizeof, prefix)(&dst, &src);
}

private template Block(size_t n, size_t alignment)
{
    align(alignment) struct Block
    {
        static if (n <= int.max) ubyte[n] bytes;
        else
        {
            ubyte[n / 2] first;
            ubyte[n - n / 2] second;
        }
    }
}

private ulong now()
{
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1_000_000_000UL + ts.tv_nsec;
}

private void fence() { asm { mfence; } }

private void flush(void* base, size_t n)
{
    const start = cast(size_t)base;
    for (size_t line = start & ~63UL; line < start + n; line += 64)
        asm { mov RAX, line; clflush [RAX]; }
}

private struct Pair(T) { T* dst; T* src; }

// Dispatch once per batch, retaining inlining and constant sizes in the loop.
private void batch(T, alias copy)(Pair!T[] pairs, size_t repeats)
{
    do
        foreach (ref p; pairs)
        {
            copy(*p.dst, *p.src);
            version (CompareTransition)
                if (readAfter) checksum += consume(cast(const(ubyte)*)p.dst, T.sizeof);
        }
    while (--repeats);
    fence();
}

private struct Candidate(T)
{
    Method method;
    void function(Pair!T[], size_t) run;
}

private enum MiB = 1UL << 20;
private enum fullStream = 30 * MiB;
private alias Samples = double[rounds][labels.length][16];

private void report(ref Samples samples, bool reuse, size_t a, size_t n, const(size_t)[] offsets)
{
    foreach (i, ref row; samples)
    {
        write(reuse ? "reuse" : "cold");
        version (CompareTransition) if (readAfter) write("Read");
        write(",", a, ",", n, ",", offsets[i / 4], ",", offsets[i % 4]);
        double best = 0;
        string highest;
        foreach (j, ref rates; row)
        {
            write(",");
            if (!rates[0]) continue;
            const rate = rates[].sort[rounds / 2];
            stdout.writef("%.6f", rate);
            if (rate > best)
            {
                highest = labels[j];
                best = rate;
            }
            else if (rate == best)
                highest ~= "|" ~ labels[j];
        }
        writeln(",", highest);
    }
    stdout.flush();
}

private void measure(size_t n, size_t a)(bool reuse, ref Random rng, size_t gap = 0)
{
    alias T = Block!(n, a);
    static assert(T.sizeof == n && T.alignof == a);
    alias C = Candidate!T;
    version (CompareTransition)
    {
        auto candidates = [C(Method.cachedAVX, &batch!(T, cached)),
                           C(Method.current, &batch!(T, updated)),
                           C(Method.streamingAVX, &batch!(T, copyStreamingAVX)),
                           C(Method.ramp, &batch!(T, ramp))];
        static if (n >= fullStream)
            candidates ~= C(Method.prefetchedAVX, &batch!(T, prefetched));
    }
    else version (CompareWidths)
    {
        // Compare streaming loops at both widths, including below the cutoff.
        static if (n < fullStream) alias avx = copyStreamingAVX;
        else alias avx = updated;
        auto methods = [C(Method.avx, &batch!(T, avx)), C(Method.avx512, &batch!(T, copy512))];
        version (CompareBatches)
        {
            methods ~= C(Method.avxWide, &batch!(T, copyWideY));
            methods ~= C(Method.avx512Wide, &batch!(T, copyWideZ));
        }
        C[order.length] candidates;
    }
    else
    {
        auto candidates = [C(Method.previous, &batch!(T, memcpyD)), C(Method.current, &batch!(T, updated))];
        static if (n >= 2048 && n < fullStream) candidates ~= C(Method.streamingAVX, &batch!(T, copyStreamingAVX));
        static if (n <= int.max) candidates ~= C(Method.repMovsb, &batch!(T, memcpyDRepMovsb));
        static if (n >= 64 && n <= 256) candidates ~= C(Method.blocks, &batch!(T, copyUnaligned));
        static if (n >= 32 && (n <= 80 || n == 96 || (n >= 512 && n <= 65536)))
            candidates ~= C(Method.plainAVX, &batch!(T, plain));
        static if (n >= 16 * MiB && n <= 64 * MiB) candidates ~= C(Method.cachedAVX, &batch!(T, cached));
    }

    enum normal = a == 1 ? [0UL, 1, 32, 63] : [0, a, 2 * a, 3 * a];
    version (CompareBatches)
        const offsets = gap == 0 ? normal : [0UL, 7, 32, 55];
    else
        enum offsets = normal;
    enum stride = (n + normal[$ - 1] + 127) & ~63UL;
    const count = max(1UL, min(256UL, (reuse ? 8192UL : MiB) / n));
    const span = count * stride;
    if (!gap) gap = span;
    enforce(gap >= span && gap % 64 == 0, "Expected separate cache-line-aligned slots");
    auto dst = cast(ubyte*)aligned_alloc(64, gap + 2 * span);
    enforce(dst !is null, "Insufficient memory for comparison");
    scope (exit) free(dst);
    auto src = dst + gap;
    auto original = src + span;
    foreach (i; 0 .. span / 8)
        (cast(ulong*)original)[i] = (i + 1) * 0x9E3779B97F4A7C15UL | 0x0101010101010101UL;

    auto pairs = new Pair!T[count];
    const repeats = reuse ? max(1UL, min(2048UL, 524288UL / (count * n))) : 1;
    version (CompareTransition)
        const budget = reuse ? 12_000_000 : 25_000_000;
    else
        const budget = reuse ? (n >= MiB ? 12_000_000 : 600_000) : 3_000_000;
    Samples samples = 0;
    foreach (round; 0 .. rounds)
    foreach (d, dstOffset; offsets)
    foreach (s, srcOffset; offsets)
    {
        foreach (i, ref p; pairs)
            p = Pair!T(cast(T*)(dst + i * stride + dstOffset), cast(T*)(src + i * stride + srcOffset));
        randomShuffle(pairs, rng);
        foreach (i, p; pairs) memcpy(p.src, original + i * n, n);
        version (CompareWidths)
        {
            // Rotate the starting method. Each method occupies every timing
            // position equally often at every pair of offsets.
            const first = (round + d + s) % order.length;
            foreach (i, step; order)
                candidates[i] = methods[(first + step) % order.length];
        }
        else
            randomShuffle(candidates, rng);
        foreach (c; candidates)
        {
            foreach (p; pairs) memset(p.dst, 0, n);
            fence();
            version (CompareTransition)
                if (reuse) c.run(pairs, 3);
            ulong copied, elapsed;
            const start = now();
            do
            {
                if (!reuse)
                {
                    foreach (p; pairs)
                    {
                        flush(p.src, n);
                        flush(p.dst, n);
                    }
                    fence();
                }
                const before = now();
                c.run(pairs, repeats);
                elapsed += now() - before;
                copied += count * repeats * n;
            }
            // A large copy can consume the whole time budget in one pass.
            // Measure at least one additional pass over the same buffers.
            while (now() - start < budget || (reuse && copied == count * n));

            foreach (i, p; pairs)
                enforce(!memcmp(p.dst, original + i * n, n) && !memcmp(p.src, original + i * n, n),
                        "Copy failed verification for " ~ labels[c.method]);
            samples[d * 4 + s][c.method][round] = cast(double)copied / elapsed;
        }
        version (CompareWidths)
        {
            write(reuse ? "reuse" : "cold", ",", a, ",", n);
            version (CompareBatches) write(",", gap);
            write(",", dstOffset, ",", srcOffset, ",", round + 1, ",", labels[first]);
            foreach (ref rates; samples[d * 4 + s])
                stdout.writef(",%.6f", rates[round]);
            writeln();
        }
    }
    version (CompareWidths) stdout.flush();
    else report(samples, reuse, a, n, offsets);
}

// Reuse the recorded size lists, including cases near the streaming cutoffs.
private size_t[] sizes(string file)()
{
    size_t[] result;
    foreach (row; import(file).splitLines[1 .. $])
        result ~= row.split[0].to!size_t;
    return result;
}

void main()
{
    version (CompareWidths)
    {
        enforce(supports512(), "Width comparison requires AVX-512F and OS support for ZMM state");
        write("workload,alignment,bytes,");
        version (CompareBatches) write("gap,");
        write("dst,src,round,first");
        foreach (label; labels) write(",", label);
        writeln();
    }
    else
    {
        write("workload,alignment,bytes,dst,src");
        foreach (label; labels) write(",", label);
        writeln(",highest");
    }
    foreach (reuse; [false, true])
        sweep(reuse);
    version (CompareTransition)
    {
        readAfter = true;
        foreach (reuse; [false, true])
            sweep(reuse);
        enforce(checksum != 0, "Expected nonzero bytes after copying");
    }
}

version (CompareTransition)
private void sweep(bool reuse)
{
    auto rng = Random(52303);
    static foreach (n; [14 * MiB, 15 * MiB, 15 * MiB + MiB / 2,
                       16 * MiB - 1, 16 * MiB, 16 * MiB + 1, 16 * MiB + MiB / 8,
                       16 * MiB + MiB / 4, 16 * MiB + MiB / 2, 16 * MiB + 3 * MiB / 4,
                       17 * MiB - 1, 17 * MiB, 17 * MiB + 1, 17 * MiB + MiB / 2,
                       18 * MiB, 18 * MiB + MiB / 2, 19 * MiB, 19 * MiB + MiB / 2,
                       20 * MiB - 1, 20 * MiB, 20 * MiB + 1, 21 * MiB, 22 * MiB,
                       23 * MiB, 24 * MiB, 26 * MiB, 27 * MiB, 28 * MiB - 1,
                       28 * MiB, 28 * MiB + 1, 29 * MiB, 30 * MiB - 1, 30 * MiB,
                       30 * MiB + 1, 31 * MiB, 32 * MiB])
        measure!(n, 1)(reuse, rng);
    static foreach (a; [16, 32])
        static foreach (n; [16 * MiB, 16 * MiB + MiB / 8, 16 * MiB + MiB / 2, 17 * MiB - a, 17 * MiB,
                           18 * MiB, 19 * MiB, 20 * MiB - a, 20 * MiB,
                           21 * MiB, 22 * MiB, 24 * MiB, 26 * MiB, 28 * MiB - a, 28 * MiB,
                           29 * MiB, 30 * MiB - a, 30 * MiB, 31 * MiB])
            measure!(n, a)(reuse, rng);
}
else version (CompareBatches)
private void sweep(bool reuse)
{
    auto rng = Random(76351);
    static foreach (n; [2048, 8192, 65536, 262144, 2 * MiB, 4 * MiB, 8 * MiB, 16 * MiB,
                       17 * MiB, 17 * MiB + 1, 20 * MiB, 24 * MiB - 1, 24 * MiB,
                       24 * MiB + 255, 28 * MiB, 32 * MiB - 256, 32 * MiB, 64 * MiB])
        measure!(n, 1)(reuse, rng);
    static foreach (a; [16, 32])
        static foreach (n; [16 * MiB, 17 * MiB, 24 * MiB, 32 * MiB - 256, 32 * MiB])
            measure!(n, a)(reuse, rng);
    // At a fixed size exercise both directions with and without prefetch.
    foreach (gap; [32 * MiB - 2048, 32 * MiB + 4096, 34 * MiB - 2048, 34 * MiB + 4096])
        measure!(17 * MiB, 1)(reuse, rng, gap);
}
else private void sweep(bool reuse)
{
    auto rng = Random(15335);
    static foreach (a; [16, 32, 1])
    {{
        enum folder = a == 1 ? "" : "align" ~ a.to!string ~ "/";
        static foreach (n; sizes!(folder ~ "linux-ryzen-9-7900x-memcpyd.txt")())
            static if (n >= minimum)
                measure!(n, a)(reuse, rng);
    }}
    static foreach (a; [2, 4, 8, 64])
        static foreach (n; [2, 4, 8, 16, 32, 48, 56, 58, 60, 64, 80, 96, 112, 128,
                           160, 192, 224, 256, 288, 320, 352, 384, 448, 512, 576, 768,
                           1024, 2048, 4096, 8192, 65536, MiB, 2 * MiB, 17 * MiB])
            static if (n >= minimum && n % a == 0)
                measure!(n, a)(reuse, rng);
}
