/// Measure the platform's memcpy with cold source and destination buffers.
module test_memcpy;

import benchmarks.cold : ColdBenchmark;
import core.stdc.string : memcpy;

// Resolve the library symbol once. Calling through a mutable function pointer
// keeps a fixed-size copy from being replaced with compiler-generated moves.
private __gshared typeof(&memcpy) platformMemcpy = &memcpy;

private void callMemcpy(T)(ref T dst, const ref T src)
{
    pragma(inline, true);
    platformMemcpy(&dst, &src, T.sizeof);
}

mixin ColdBenchmark!(callMemcpy, "memcpy");

unittest
{
    S!81 src, dst;
    foreach (i, ref b; src.x)
        b = cast(ubyte)(i + 1);
    const original = src;
    callMemcpy(dst, src);
    assert(dst == original && src == original);
}

void main(string[] args)
{
    runBenchmarks(args);
}
