/// Measure memcpyD with cold source and destination buffers.
module test_memcpyd;

import memcpyd : memcpyD;
import benchmarks.cold : ColdBenchmark;

mixin ColdBenchmark!memcpyD;

unittest
{
    import std.algorithm : equal;

    assert(batchSize(1) == 256);
    assert(batchSize(524288) == 2);
    assert(batchSize(1048577) == 1);
    assert(batchSize(1UL << 31) == 1);
    assert(cacheLines(64, 64).equal([64]));
    assert(cacheLines(63, 1).equal([0]));
    assert(cacheLines(63, 2).equal([0, 64]));
    assert(cacheLines(65, 128).equal([64, 128, 192]));
}

unittest
{
    import std.exception : assertThrown;

    static void copyBackwards(ref int dst, ref int src)
    {
        src = dst;
    }

    align(cacheLineBytes) int dst, src;
    const int original = 2;
    assertThrown(benchmark!(int, copyBackwards)([CopyPair!int(&dst, &src)], cast(const(ubyte)*)&original));
}

void main(string[] args)
{
    runBenchmarks(args);

    // Uncomment individual cases to exercise memcpyD's scalar overload.
    // import std.stdio : writeln;
    // writeln("");
    // test!bool;
    // test!ubyte;
    // test!byte;
    // test!ushort;
    // test!short;
    // test!uint;
    // test!int;
    // test!ulong;
    // test!long;
    // test!float;
    // test!double;
    // test!real;
}
