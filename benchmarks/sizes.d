/// Sizes shared by the runner and the D benchmark drivers.
module benchmarks.sizes;

struct SizeRange
{
    size_t first = 1;
    size_t last = size_t.max;
}

SizeRange parseRange()(string spec)
{
    import std.algorithm : all;
    import std.ascii : isDigit;
    import std.conv : to;
    import std.exception : enforce;
    import std.string : indexOf;

    enum usage = "Expected --range=FIRST:LAST with positive byte counts and FIRST <= LAST";
    const split = spec.indexOf(':');
    enforce(split > 0 && split + 1 < spec.length &&
        spec[0 .. split].all!isDigit && spec[split + 1 .. $].all!isDigit, usage);
    const first = spec[0 .. split].to!size_t;
    const last = spec[split + 1 .. $].to!size_t;
    enforce(first > 0 && first <= last, usage);
    return SizeRange(first, last);
}

unittest
{
    import std.exception : assertThrown;

    assert(parseRange("1:1024") == SizeRange(1, 1024));
    assert(parseRange("131:131") == SizeRange(131, 131));
    foreach (invalid; ["", "0:1", "7:3", "12", ":5", "1:", "-1:8", "1:2:3", "1:1KiB"])
        assertThrown(parseRange(invalid));
}

// Keep the C assignment cases in test-gcc.c in sync. Each size must be
// a multiple of the type alignment so struct padding never adds bytes.
size_t[] benchmarkSizes()(size_t alignment)
{
    assert(alignment == 1 || alignment == 16 || alignment == 32);
    size_t[] sizes;
    for (size_t n = alignment; n <= 1024; n += alignment)
        sizes ~= n;

    size_t[] larger;
    enum MiB = 1UL << 20;
    enum capacity = 16 * MiB;
    enum oldCutoff = 17 * MiB;
    enum previousCutoff = 20 * MiB;
    enum originalCutoff = 24 * MiB;
    enum large = 28 * MiB;
    enum fullStream = 30 * MiB;
    enum twoGiB = 1UL << 31;
    if (alignment > 1)
    {
        // Explicit type alignment selects different AVX loop prefixes.
        const a = alignment;
        larger = [
            1040, 1056, 1152,
            2048 - a, 2048, 2048 + a, 4096, 8192, 16384, 65536, 262144,
            2 * MiB, 15 * MiB, capacity - a, capacity, capacity + a,
            capacity + MiB / 8, capacity + MiB / 2,
            oldCutoff - a, oldCutoff, oldCutoff + a,
            18 * MiB, 19 * MiB, previousCutoff - a, previousCutoff, previousCutoff + a,
            21 * MiB, 22 * MiB, 23 * MiB,
            originalCutoff - a, originalCutoff, originalCutoff + a,
            26 * MiB, 27 * MiB, large - a, large, large + a,
            29 * MiB, fullStream - a, fullStream, fullStream + a, 31 * MiB,
            32 * MiB - 256, 32 * MiB - a, 32 * MiB, 32 * MiB + a
        ];
    }
    else
    {
        larger = [
            1025, 1055, 1056, 1057, 1151, 1152, 1153,
            // Sample the sizes where the fastest store policy changes.
            2047, 2048, 2049, 4096, 8192, 16384, 32768, 65536, 131072,
            262144, 524288, MiB, 2 * MiB - 1, 2 * MiB, 2 * MiB + 1,
            4 * MiB, 8 * MiB, 12 * MiB, 14 * MiB, 15 * MiB, 15 * MiB + MiB / 2,
            capacity - 1, capacity, capacity + 1, capacity + MiB / 8,
            capacity + MiB / 4, capacity + MiB / 2, capacity + 3 * MiB / 4,
            // Keep the previous 17 MiB samples for direct comparisons.
            oldCutoff - 1, oldCutoff, oldCutoff + 1, oldCutoff + 63, oldCutoff + 255,
            oldCutoff + 256, oldCutoff + 257, oldCutoff + MiB / 2,
            18 * MiB, 18 * MiB + MiB / 2, 19 * MiB, 19 * MiB + MiB / 2,
            previousCutoff - 1, previousCutoff, previousCutoff + 1,
            21 * MiB, 22 * MiB, 23 * MiB,
            originalCutoff - 1, originalCutoff, originalCutoff + 1, originalCutoff + 63,
            originalCutoff + 255, originalCutoff + 256, originalCutoff + 257,
            26 * MiB, 27 * MiB, large - 1, large, large + 1,
            29 * MiB, fullStream - 1, fullStream, fullStream + 1, 31 * MiB,
            // At 32 MiB - 256 the slot spacing selects reverse streaming.
            32 * MiB - 256, 32 * MiB - 1, 32 * MiB, 32 * MiB + 1, 64 * MiB,
            128 * MiB, 256 * MiB, 512 * MiB, 1024 * MiB,
            // Catch truncated lengths and sign-extended displacements.
            twoGiB - 1, twoGiB, twoGiB + 1
        ];
    }
    foreach (n; larger)
        if (n % alignment == 0)
            sizes ~= n;
    return sizes;
}

unittest
{
    import std.algorithm : equal, isStrictlyMonotonic;
    import std.range : iota;

    foreach (a; [1, 16, 32])
    {
        const sizes = benchmarkSizes(a);
        assert(sizes[0 .. 1024 / a].equal(iota(a, 1025, a)));
        assert(sizes[1024 / a] > 1024);
        assert(sizes.isStrictlyMonotonic);
        foreach (n; sizes) assert(n % a == 0);
    }
}
