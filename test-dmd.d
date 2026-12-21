/// Measure DMD's built-in struct assignment with cold buffers.
module test_dmd;

import benchmarks.cold : ColdBenchmark;

private void assignDMD(T)(ref T dst, const ref T src)
{
    pragma(inline, true);
    dst = src;
}

mixin ColdBenchmark!assignDMD;

unittest
{
    S!81 src, dst;
    foreach (i, ref b; src.x)
        b = cast(ubyte)(i + 1);
    const original = src;
    assignDMD(dst, src);
    assert(dst == original && src == original);
}

void main(string[] args)
{
    runBenchmarks(args);
}
