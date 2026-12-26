/// Copies scalar values and struct representations with `memcpyD(dst, src)`.
/// The argument type determines the copy size at compile time.
module memcpyd;

import core.bitop : bsr;
import std.traits : hasIndirections, isAssignable, isIntegral, isScalarType;

// memcpyD overloads

/// Assigns the scalar value of `src` to `dst` using D's built-in assignment.
///
/// Floating-point assignment can change the bit pattern of a signaling NaN.
///
/// Params:
///     T = Scalar type assignable from `const(T)`.
///     dst = Variable that receives the value.
///     src = Value to assign.
void memcpyD(T)(ref T dst, const ref T src)
    // Scalars have built-in assignment. Keep structs out of this overload
    // because their assignment operators can do more than copy bytes.
    if (isScalarType!T)
{
    pragma(inline, true)
    dst = src;
}

/// Copies all `T.sizeof` bytes of a plain struct, including padding.
///
/// This overload is callable from `@safe` code. The source and destination
/// must not overlap.
///
/// Params:
///     T = Plain data struct assignable from `const(T)`, with no indirections
///         or user-defined `opAssign`.
///     dst = Struct whose contents are replaced.
///     src = Struct whose bytes are read.
void memcpyD(T)(ref T dst, const ref T src) @trusted
    // Allow @safe callers only for structs whose bytes can stand in for
    // assignment from const without bypassing custom behavior or aliasing data.
    if (is(T == struct) && canCopyAsValue!T)
{
    copyStruct(dst, src);
}

/// Makes a shallow copy of all `T.sizeof` bytes, including padding.
///
/// This `@system` overload bypasses copy constructors, assignment operators
/// and destruction of the old destination value. The caller must ensure
/// that overwriting `dst` and sharing any references with `src` preserve
/// ownership, lifetimes and constness. The two structs must not overlap.
///
/// Params:
///     T = Struct type that does not qualify for the `@trusted` overload.
///     dst = Struct whose contents are overwritten.
///     src = Struct whose bytes are read. Referenced objects are shared.
void memcpyD(T)(ref T dst, const ref T src) @system
    // Other structs may own resources or contain references. Require
    // @system callers to account for the effects of a shallow copy.
    if (is(T == struct) && !canCopyAsValue!T)
{
    copyStruct(dst, src);
}

// Utilities

/// Whether a byte copy of `T` can replace assignment from `const(T)` in
/// `@safe` code without bypassing custom behavior or stripping constness
/// from referenced data.
private enum canCopyAsValue(T) = __traits(isPOD, T) && !hasIndirections!T &&
    !__traits(hasMember, T, "opAssign") && isAssignable!(T, const(T));

/// Tests whether an integer has a single set bit.
///
/// Params:
///     T = Integral type of the argument.
///     x = Integer to test.
///
/// Returns:
///     `true` if exactly one bit is set after integer promotion, or
///     `false` for zero and values with multiple bits set.
bool isPowerOf2(T)(T x)
    // Restrict this test to integers because it uses subtraction and a
    // bitwise AND to clear the lowest set bit.
    if (isIntegral!T)
{
    // Zero also passes the bitwise test, but a power of two needs one set bit.
    return (x != 0) && ((x & (x - 1)) == 0);
}

/// Rounds a tail of 1 to 31 bytes up to the nearest power of two.
/// If `bytes` is already a power of two, keep it. Otherwise select the
/// bit above its highest set bit.
private enum tailWidth(size_t bytes) = isPowerOf2(bytes) ? bytes : 2 << bsr(bytes);

/// Copies one fixed-width block between possibly unaligned x86-64 addresses.
/// The source and destination ranges must not overlap.
///
/// Params:
///     width = Number of bytes to transfer (1, 2, 4, 8 or 16).
///     dst = Start of a writable range of at least `width` bytes.
///     src = Start of a readable range of at least `width` bytes.
private void copyBlock(size_t width)(ubyte* dst, const(ubyte)* src)
{
    pragma(inline, true);
    // A 16-byte block fills one SIMD vector. Use unaligned operations
    // because a byte-aligned struct can start at any address.
    static if (width == 16)
    {
        import core.simd : void16, loadUnaligned, storeUnaligned;
        storeUnaligned(cast(void16*)dst, loadUnaligned(cast(const(void16)*)src));
    }
    // Smaller blocks fit in scalar registers. On x86-64 these loads and
    // stores tolerate unaligned addresses, but must stay inside the block.
    else
    {
        // Eight bytes fit in one 64-bit register.
        static if (width == 8) alias Word = ulong;
        // For four bytes, uint keeps both accesses within the block.
        else static if (width == 4) alias Word = uint;
        // For two bytes, a single ushort access covers both bytes exactly.
        else static if (width == 2) alias Word = ushort;
        // For a single byte, even a ushort would cross the block boundary.
        else static if (width == 1) alias Word = ubyte;
        // Reject unsupported widths at compile time so a new caller cannot
        // silently copy the wrong number of bytes.
        else static assert(false);
        *cast(Word*)dst = *cast(const(Word)*)src;
    }
}

// Specialized implementations

// D_AVX means the target supports AVX instructions. D_InlineAsm_X86_64
// means the compiler accepts the x86-64 assembly used here. Define useAVX
// only when both conditions hold so the helper and its callers agree.
version (D_AVX) version (D_InlineAsm_X86_64) version = useAVX;

/// Copies a struct using the implementation selected for the target,
/// `T.sizeof` and `T.alignof`. The inline AVX paths also check the actual
/// addresses because a packed field can have weaker alignment than its type.
///
/// Params:
///     T = Struct type accepted by the calling `memcpyD` overload.
///     dst = Writable struct whose bytes are replaced.
///     src = Readable struct whose storage must not overlap `dst`.
private void copyStruct(T)(ref T dst, const ref T src)
{
    // Select the 32-byte copy paths only when the build supports both
    // AVX instructions and the inline assembly used by copyAVX.
    version (useAVX)
    {
        // DMD 2.114.0 (-O -inline) inlines five 16-byte transfers in the
        // benchmark loop. At 81 bytes a sixth transfer turns copyUnaligned
        // into a call. Once we pay for a call, copyAVX can cover 81 bytes
        // with just three 32-byte transfers, even on misaligned addresses.
        enum useAVXHelper = T.sizeof >= 81;

        // At large sizes full streaming leads for cold copies and the
        // cached loop loses its advantage on repeated copies.
        static if (T.sizeof >= streamingThreshold)
            copyStreaming!(T.sizeof)(&dst, &src);
        // DMD inlines the aligned vector assignments. The gain on repeated
        // copies falls off beyond ten vectors on the Ryzen 9 7900X.
        else static if (T.sizeof >= 64 && T.sizeof <= 320 && T.sizeof % 32 == 0)
        {
            import core.simd : void32;
            // The low five bits of the OR are zero only when both addresses
            // are 32-byte aligned. DMD may emit VMOVDQA, and a packed field
            // can violate its type's declared alignment.
            if (((cast(size_t)&dst | cast(size_t)&src) & 31) == 0)
            {
                // Each 32-byte step preserves the alignment checked above.
                static foreach (i; 0 .. T.sizeof / 32)
                    (cast(void32*)&dst)[i] = (cast(const(void32)*)&src)[i];
            }
            // At 64 bytes four unaligned 16-byte moves still inline.
            else static if (useAVXHelper)
                copyAVX!(T.sizeof, 0)(&dst, &src);
            else
                copyUnaligned(dst, src);
        }
        else static if (useAVXHelper)
        {
            // Skip alignment work below 512 B or when T already promises
            // 32-byte alignment. Otherwise reserve 16 bytes for a 16-byte
            // aligned type and 32 for any weaker alignment. All three paths
            // use unaligned moves so they also work for packed fields.
            enum prefix = T.sizeof < 512 || T.alignof >= 32 ? 0 :
                          T.alignof >= 16 ? 16 : 32;
            static if (T.sizeof < mixedStart)
                copyAVX!(T.sizeof, prefix)(&dst, &src);
            else static if (T.sizeof < prefetchOnlyStart)
            {
                // Fixed splits measured with both repeated copies and a
                // subsequent read. Each split preserves the type alignment
                // used to choose the cached loop's alignment step.
                enum MiB = 1 << 20;
                enum streamed = T.sizeof < 17 * MiB + MiB / 2 ? 2 * MiB :
                                T.sizeof < 18 * MiB + MiB / 2 ? 4 * MiB : 8 * MiB;
                copyStreaming!streamed(&dst, &src);
                copyAVX!(T.sizeof - streamed, prefix, 8192)(
                    cast(ubyte*)&dst + streamed, cast(const(ubyte)*)&src + streamed);
            }
            else
                // At these sizes prefetching only the source with NTA
                // and caching the entire destination won with reuse.
                copyAVX!(T.sizeof, prefix, 2048)(&dst, &src);
        }
        else
            copyUnaligned(dst, src);
    }
    // Without the AVX helper, use REP MOVSB from 1 KiB onward to keep
    // large copies from generating a long sequence of unrolled moves.
    else static if (T.sizeof >= 1024)
        memcpyDRepMovsb(dst, src);
    // Below 1 KiB the non-AVX build uses unrolled block copies.
    else
        copyUnaligned(dst, src);
}

/// Copies a struct using an unrolled sequence of unaligned block transfers.
/// A partial final block may repeat bytes from the previous transfer, but
/// every access stays within the two objects.
///
/// Params:
///     T = Struct type whose size determines the blocks and final transfer.
///     dst = Writable struct at any byte alignment.
///     src = Readable struct at any byte alignment, disjoint from `dst`.
private void copyUnaligned(T)(ref T dst, const ref T src)
{
    // When the target supports SIMD, copyBlock can move 16 unaligned bytes.
    version (D_SIMD) enum maxWidth = 16;
    // Without SIMD, cap the width at the largest scalar move in copyBlock.
    else enum maxWidth = 8;
    enum end = T.sizeof;
    // For a smaller object, choose the largest power of two that fits in it.
    enum width = end < maxWidth ? 1 << bsr(end) : maxWidth;

    auto d = cast(ubyte*)&dst;
    auto s = cast(const(ubyte)*)&src;
    // Emit one copy per complete block at compile time so the inlined
    // code needs no loop counter. Handle any partial block separately.
    static foreach (i; 0 .. end / width)
        copyBlock!width(d + i * width, s + i * width);

    enum remaining = end % width;
    // A zero remainder means the copy is complete. tailWidth also needs
    // a nonzero input because zero has no highest set bit.
    static if (remaining)
    {
        // Anchor the transfer at the end so any overlap stays inside the object.
        enum tail = tailWidth!remaining;
        enum offset = end - tail;
        copyBlock!tail(d + offset, s + offset);
    }
}

/// Copies `T.sizeof` bytes forward using the x86-64 `rep movsb` instruction.
///
/// The 64-bit byte count supports copies too large for the AVX helper's
/// signed offsets. This raw copy bypasses assignment and lifetime hooks.
/// The caller must manage any resources held by either object.
///
/// Params:
///     T = Type that determines the byte count, including any padding.
///     dst = Writable object whose bytes are overwritten.
///     src = Readable object whose storage must not overlap `dst`.
void memcpyDRepMovsb(T)(ref T dst, const ref T src)
{
    // pragma(inline, true) // cannot inline a function with ASM in DMD
    asm pure nothrow @nogc
    {
        mov RSI, src;
        mov RDI, dst;
        cld;
        mov RCX, T.sizeof;
        rep;
        movsb;
    }
}

// Compile the assembly helper only in builds that can emit these AVX moves.
version (useAVX)
{
    /// Copies `n` bytes between non-overlapping ranges using x86-64 AVX.
    ///
    /// DMD's unaligned SIMD intrinsics handle only 16 bytes. The assembly
    /// uses `vmovdqu` for 32-byte transfers at any alignment. Copies through
    /// 256 bytes are unrolled. Larger copies use a 256-byte loop.
    ///
    /// Params:
    ///     n = Compile-time byte count from 32 through `int.max`, inclusive.
    ///     prefix = Bytes copied before shifting the loop pointers. Use 0
    ///         to skip the shift, 16 for a possible 16-byte shift or 32
    ///         for a shift of up to 31 bytes.
    ///     readAhead = Source prefetch distance in bytes, or zero to disable.
    ///     dst = Start of a writable range of at least `n` bytes.
    ///     src = Start of a readable range of at least `n` bytes.
    private extern(C) void copyAVX(size_t n, size_t prefix, size_t readAhead = 0)
        (void* dst, const(void)* src) pure nothrow @nogc
    {
        // The object must hold a full 32-byte transfer, and the offsets
        // used to address its tail must fit in signed 32-bit displacements.
        static assert(n >= 32 && n <= int.max);
        // Zero skips the alignment step. Otherwise the reserved prefix
        // must match the 16- or 32-byte move that covers the pointer shift.
        static assert(prefix == 0 || prefix == 16 || prefix == 32);

        // Leaf function using only volatile registers in both x86-64 C ABIs.
        asm pure nothrow @nogc { naked; }
        // Windows x64 passes dst in RCX and src in RDX. Save src in RAX
        // before reusing RDX for the destination.
        version (Windows)
            asm pure nothrow @nogc { mov RAX, RDX; mov RDX, RCX; }
        // The System V ABI passes dst in RDI and src in RSI. Put them in
        // the same registers so both ABIs can share the copy instructions.
        else
            asm pure nothrow @nogc { mov RAX, RSI; mov RDX, RDI; }

        // Unroll copies through 256 bytes. For larger copies, reserve the
        // maximum pointer shift so the 256-byte loop count stays constant
        // regardless of the destination address.
        enum batches = n <= 256 ? 0 : (n - prefix) / 256;
        enum bulk = batches * 256;

        // A nonzero prefix lets the loop start past byte zero. Copy the
        // leading bytes first so advancing both pointers leaves no gap.
        static if (prefix)
        {
            // For a type aligned to 16 bytes, bit 4 of dst selects a shift
            // of 0 or 16 to reach a 32-byte boundary. A packed field may
            // remain unaligned, which the loop's VMOVDQU stores tolerate.
            static if (prefix == 16)
                asm pure nothrow @nogc
                {
                    vmovdqu XMM0, [RAX];
                    vmovdqu [RDX], XMM0;
                    mov R8, RDX;
                    and R8, 16;
                }
            // Weaker alignment can require any shift from 0 to 31 bytes.
            // A 32-byte copy covers them all, and (-dst) & 31 gives the
            // distance to the next boundary, or zero when already aligned.
            else
                asm pure nothrow @nogc
                {
                    vmovdqu YMM0, [RAX];
                    vmovdqu [RDX], YMM0;
                    mov R8, RDX;
                    neg R8;
                    and R8, 31;
                }
            // Advance only the loop pointers. Keep both bases for the tail.
            asm pure nothrow @nogc
            {
                lea R10, [RAX + R8];
                lea R11, [RDX + R8];
            }
        }
        else static if (batches)
            asm pure nothrow @nogc { mov R10, RAX; mov R11, RDX; }

        // Emit the loop only for a positive batch count. It tests RCX
        // after the first copy, so a zero starting count would wrap around.
        static if (batches)
        {
            asm pure nothrow @nogc { mov RCX, batches; }
          next:
            static if (readAhead)
            {
                // Give the destination priority in cache by fetching the
                // source with PREFETCHNTA. Stop before the last full batch
                // so even an unaligned source stays within the object.
                static assert(readAhead % 256 == 0);
                enum ahead = readAhead / 256;
                asm pure nothrow @nogc
                {
                    cmp RCX, ahead;
                    jbe transfer;
                    prefetchnta [R10 + readAhead];
                    prefetchnta [R10 + readAhead + 64];
                    prefetchnta [R10 + readAhead + 128];
                    prefetchnta [R10 + readAhead + 192];
                }
            }
            asm pure nothrow @nogc
            {
              transfer:
                vmovdqu YMM0, [R10];
                vmovdqu YMM1, [R10 + 32];
                vmovdqu YMM2, [R10 + 64];
                vmovdqu YMM3, [R10 + 96];
                vmovdqu [R11], YMM0;
                vmovdqu [R11 + 32], YMM1;
                vmovdqu [R11 + 64], YMM2;
                vmovdqu [R11 + 96], YMM3;
                // Reuse the same four volatile registers for the second half.
                vmovdqu YMM0, [R10 + 128];
                vmovdqu YMM1, [R10 + 160];
                vmovdqu YMM2, [R10 + 192];
                vmovdqu YMM3, [R10 + 224];
                vmovdqu [R11 + 128], YMM0;
                vmovdqu [R11 + 160], YMM1;
                vmovdqu [R11 + 192], YMM2;
                vmovdqu [R11 + 224], YMM3;
                add R10, 256;
                add R11, 256;
                dec RCX;
                jnz next;
            }
        }

        // Copy the tail last to keep the memory accesses moving forward.
        // RAX and RDX still point to the original objects, so any overlap
        // with the shifted loop stays inside the objects. With no loop
        // these transfers cover the entire copy.
        static foreach (i; 0 .. (n - bulk + 31) / 32)
        {{
            enum pos = bulk + i * 32;
            enum left = n - pos;
            // Full vectors start at pos. For a partial vector, round the
            // width up and count back from n to keep the move in bounds.
            enum width = left >= 32 ? 32 : tailWidth!left;
            enum disp = left >= 32 ? pos : n - width;

            // The loop counter is now free. For a one-byte tail,
            // use just CL to avoid touching any neighboring bytes.
            static if (width == 1)
                asm pure nothrow @nogc { mov CL, [RAX + disp]; mov [RDX + disp], CL; }
            // Exactly two bytes fit in CX without repeating an earlier byte.
            else static if (width == 2)
                asm pure nothrow @nogc { mov CX, [RAX + disp]; mov [RDX + disp], CX; }
            // Three or four bytes fit in ECX with at most one byte of overlap.
            else static if (width == 4)
                asm pure nothrow @nogc { mov ECX, [RAX + disp]; mov [RDX + disp], ECX; }
            // RCX covers a tail of 5–8 bytes with one load and one store.
            else static if (width == 8)
                asm pure nothrow @nogc { mov RCX, [RAX + disp]; mov [RDX + disp], RCX; }
            // For 9–16 bytes, an XMM move covers the tail with less overlap
            // than a full 32-byte transfer.
            else static if (width == 16)
                asm pure nothrow @nogc { vmovdqu XMM0, [RAX + disp]; vmovdqu [RDX + disp], XMM0; }
            // Full blocks and tails of 17–31 bytes need the entire YMM register.
            else
                asm pure nothrow @nogc { vmovdqu YMM0, [RAX + disp]; vmovdqu [RDX + disp], YMM0; }
        }}
        asm pure nothrow @nogc { vzeroupper; ret; }
    }

    // Throughput crossovers on the Ryzen 9 7900X. Source plus destination
    // approach the 32 MiB shared L3 at about 16 MiB per object. The best
    // store choice also depends on when the destination will be read.
    private enum mixedStart = 16 * 1024 * 1024 + 128 * 1024;
    private enum prefetchOnlyStart = 21 * 1024 * 1024;
    private enum streamingThreshold = 30 * 1024 * 1024;

    /// Copy whole cache lines with non-temporal AVX stores. R8 and RCX
    /// count remaining bytes and batches, so even a copy of 2 GiB or more
    /// needs only small instruction displacements.
    private void copyStreaming(size_t n)(void* dst, const(void)* src) pure nothrow @nogc
    {
        static assert(n >= 63 + 128);
        asm pure nothrow @nogc
        {
            mov RSI, src;
            mov RDI, dst;
            mov R8, n;

            // Use the actual destination, including for packed fields.
            // Leave the first partial line out of the streaming loop.
            mov RCX, RDI;
            neg RCX;
            and RCX, 63;
            sub R8, RCX;
            cld;
            rep;
            movsb;

            // Save the tail addresses before choosing a traversal direction.
            mov RCX, R8;
            and RCX, -128;
            lea R10, [RSI + RCX];
            lea R11, [RDI + RCX];

            // On the 7900X, forward streaming stalls when the low 21 bits
            // of a store address nearly match an upcoming load. Walk the
            // same disjoint 128-byte batches backwards for that spacing.
            mov R9, 128;
            mov RDX, RDI;
            sub RDX, RSI;
            mov EAX, EDX;
            and EAX, 0x1FFFFF;
            cmp EAX, 4096;
            jae forward;
            lea RSI, [R10 - 128];
            lea RDI, [R11 - 128];
            neg R9;
          forward:
            shr RCX, 7;

            // Stop prefetching with 32 batches (4 KiB) left so both
            // reads stay inside the source in either direction. Near
            // multiples of 32 MiB of separation, skip it altogether.
            mov RAX, R9;
            shl RAX, 5;
            add EDX, 16384;
            and EDX, 0x1FFFFFF;
            cmp EDX, 32768;
            mov EDX, 32;
            cmovb RDX, RCX;

          next:
            cmp RCX, RDX;
            jbe transfer;
            prefetcht0 [RSI + RAX];
            prefetcht0 [RSI + RAX + 64];
          transfer:
            vmovdqu YMM0, [RSI];
            vmovdqu YMM1, [RSI + 32];
            vmovdqu YMM2, [RSI + 64];
            vmovdqu YMM3, [RSI + 96];
            vmovntdq [RDI], YMM0;
            vmovntdq [RDI + 32], YMM1;
            vmovntdq [RDI + 64], YMM2;
            vmovntdq [RDI + 96], YMM3;
            add RSI, R9;
            add RDI, R9;
            dec RCX;
            jnz next;

            // The saved tail follows the bulk even for a backwards loop.
            // Order the non-temporal stores before later caller stores.
            mov RSI, R10;
            mov RDI, R11;
            mov RCX, R8;
            and RCX, 127;
            rep;
            movsb;
            sfence;
            vzeroupper;
        }
    }
}

// Unit tests

@safe unittest
{
    import std.meta : AliasSeq;

    static void check(T)(T low, T high)
    {
        // Alternate values so each call must change the destination.
        T dst = low;
        foreach (expected; [high, low])
        {
            const T src = expected;
            memcpyD(dst, src);
            assert(dst == expected, T.stringof);
            assert(src == expected, T.stringof);
        }
    }

    enum Code : ushort { first = 1, last = 0xABCD }
    static foreach (T; AliasSeq!(bool, byte, ubyte, short, ushort, int, uint, long, ulong,
                                 char, wchar, dchar, Code))
        check!T(T.min, T.max);

    static if (is(cent))
    {
        check!cent(cent.min, cent.max);
        check!ucent(ucent.min, ucent.max);
    }

    // Use finite values because NaN would fail equality even after a correct copy.
    static foreach (T; AliasSeq!(float, double, real))
        check!T(-1.25, T.max);
}

// Only unit tests need a byte-aligned struct for each exact copy size.
version (unittest)
private struct TestStruct(size_t size)
{
    ubyte[size] x;
}

@safe unittest
{
    TestStruct!31 src, dst;
    src.x[] = 0xA5;
    memcpyD(dst, src);
    // A 31-byte value exercises a partial final transfer. Verify that
    // the overload available to @safe code copied the entire payload.
    assert(dst == src);

    static struct WithPointer { int* p; }
    WithPointer a, b;
    // A raw pointer copy could expose const data through a mutable alias.
    // The call must therefore fail to compile in this @safe test.
    static assert(!__traits(compiles, memcpyD(a, b)));
}

@system unittest
{
    // The compiler can also supply the struct type explicitly for a shallow copy.
    static struct WithPointer { int* p; }
    int value = 42;
    WithPointer dst, src = WithPointer(&value);
    memcpyD!WithPointer(dst, src);
    assert(dst.p == &value && src.p == &value);
}

unittest
{
    /// Checks the copied bytes, the unchanged source and both destination
    /// guards across independently varied source and destination offsets.
    ///
    /// Params:
    ///     n = Exact size in bytes of the byte-aligned test struct.
    ///     streaming = Exercise the streaming loop directly with small buffers.
    static void check(size_t n, bool streaming = false)()
    {
        align(64) ubyte[n + 192] src, dst;
        // Vary the bytes to expose shifted copies. Keep them nonzero so
        // any skipped byte stands out against the cleared destination.
        foreach (i, ref b; src)
            b = cast(ubyte)(1 + i % 251);
        const original = src;

        // Vary both addresses across a cache line to exercise every possible
        // loop shift. Leave at least 64 guard bytes on each side.
        foreach (d; 64 .. 128)
        foreach (s; 64 .. 128)
        {
            dst[] = 0;
            auto expected = dst;
            expected[d .. d + n] = original[s .. s + n];

            static if (streaming)
                copyStreaming!n(&dst[d], &src[s]);
            else
                memcpyD(*cast(TestStruct!n*)&dst[d], *cast(const(TestStruct!n)*)&src[s]);
            // A reversed copy or a stray store could corrupt the source
            // even if the two payloads end up equal.
            assert(src == original);
            // Compare the whole buffer to catch incorrect payload bytes
            // and writes into either guard region.
            assert(dst == expected);
        }
    }

    // Exercise both sides of the 81-byte cutoff, the aligned vector path
    // and every AVX tail width through five complete vectors.
    static foreach (n; 1 .. 161)
        check!n();
    // Probe vector and loop boundaries, especially the first looped AVX
    // copy at 257 bytes and the alignment change at 512 bytes. Include a
    // 64 KiB copy to exercise repeated loop iterations.
    static foreach (n; [255, 256, 257, 258, 260,
                        264, 265, 272, 273, 287, 288, 319, 320, 321, 383, 384, 385,
                        511, 512, 513, 543, 544, 545, 767, 768, 769,
                        1023, 1024, 1025, 1026, 1027, 1028, 1032, 1033, 1040, 1041,
                        1055, 1056, 1057, 1151, 1152, 1153, 2048, 2049,
                        4095, 4096, 4097, 65536])
        check!n();

    version (useAVX)
    {
        // Varying the shift from 0 to 63 at the first two sizes exercises
        // every 0–127 byte tail, including a single full batch.
        static foreach (n; [191, 255, 256, 257, 2047, 2048, 2049, 4097])
            check!(n, true)();
    }
}

// Force both directions with and without prefetch, including a misaligned
// destination and an incomplete final batch. Use heap storage for large tests.
version (useAVX) unittest
{
    enum MiB = 1024 * 1024;
    enum n = streamingThreshold + 17;
    static assert(n < 32 * MiB - 1, "Keep the test buffers disjoint at the smallest spacing");
    auto storage = new ubyte[34 * MiB + n + 8192];
    auto src = storage.ptr + 67;
    foreach (i; 0 .. n)
        src[i] = cast(ubyte)(1 + i % 251);
    const original = src[0 .. n].dup;

    void check(size_t bytes)(ubyte* dst)
    {
        alias Block = TestStruct!bytes;
        dst[-1] = dst[bytes] = 0xA5;
        dst[0 .. bytes] = 0;
        memcpyD(*cast(Block*)dst, *cast(const(Block)*)src);
        assert(src[0 .. n] == original && dst[0 .. bytes] == original[0 .. bytes]);
        assert(dst[-1] == 0xA5 && dst[bytes] == 0xA5);
    }

    foreach (gap; [32 * MiB, 34 * MiB])
    foreach (offset; [-1, 0, 1, 128, 4095, 4096])
        check!n(src + gap + offset);

    // Check both sides of every change in the store and prefetch policy.
    static foreach (boundary; [mixedStart, 17 * MiB + MiB / 2, 18 * MiB + MiB / 2,
                              prefetchOnlyStart, streamingThreshold])
        static foreach (bytes; [boundary - 1, boundary, boundary + 1])
            check!bytes(src + 34 * MiB + 1);
}

@safe unittest
{
    /// Checks that copying between aligned objects and packed fields
    /// preserves the source and the bytes around the destination field.
    ///
    /// Params:
    ///     alignment = Declared alignment of the block in bytes.
    ///     n = Payload size in bytes, a multiple of `alignment` to avoid padding.
    static void check(size_t alignment, size_t n)()
    {
        align(alignment) struct Block { ubyte[n] bytes; }
        struct Packed(size_t offset)
        {
            align(1):
            ubyte[offset] prefix;
            Block block;
            ubyte suffix;
        }
        // Check that the type has the alignment under test and that
        // trailing padding has not changed the requested copy length.
        static assert(Block.alignof == alignment && Block.sizeof == n);
        // Packing must place the fields at offsets 1 and 17. Both addresses
        // are misaligned, but bit 4 differs for the 16-byte alignment step.
        static assert(Packed!1.block.offsetof == 1 && Packed!17.block.offsetof == 17);
        align(64) Packed!1 src;
        align(64) Packed!17 dst;
        align(64) Block aligned, copy;
        // A changing, nonzero pattern exposes skipped bytes and transfers
        // that start at the wrong offset within the packed field.
        foreach (i, ref b; src.block.bytes)
            b = cast(ubyte)(1 + i % 251);
        const original = src;
        dst.prefix[] = dst.suffix = 0x5A;

        memcpyD(dst.block, src.block);
        // Both fields are packed. Even a 16-byte shift leaves the destination
        // misaligned, so verify that the entire payload still arrives intact.
        assert(dst.block == original.block);

        memcpyD(aligned, src.block);
        // An aligned destination needs no shift. Check that an unaligned
        // source alone cannot disturb the copy.
        assert(aligned == original.block);

        memcpyD(copy, aligned);
        // With both addresses aligned, verify the same result against the
        // original bytes, including sizes eligible for aligned AVX moves.
        assert(copy == original.block);

        dst.block.bytes[] = 0;
        memcpyD(dst.block, aligned);
        // Only the destination is packed. Clearing the previous result
        // makes any skipped store visible in this comparison.
        assert(dst.block == original.block);
        // Neither copy from the packed source may change its payload or
        // the neighboring fields.
        assert(src == original);
        // Inspect every byte before the destination. A changed 0x5A marker
        // would reveal a store that started before the packed field.
        foreach (b; dst.prefix) assert(b == 0x5A);
        // The marker immediately after the field catches a final transfer
        // that extends past the object.
        assert(dst.suffix == 0x5A);
    }

    // Multiples of 32 keep the same size at both alignments. Test both
    // declarations for small copies and around the 512-byte threshold.
    static foreach (n; [32, 64, 96, 128, 160, 192, 224, 256, 288, 320, 352,
                        480, 512, 544, 992, 1024, 1056, 1152, 2048])
    {
        check!(16, n)();
        check!(32, n)();
    }
    // Only align(16) preserves these sizes. Include the last inline size
    // before the cutoff (80) and a 16-byte tail in copyAVX (112).
    static foreach (n; [80, 112, 496, 528, 1008, 1040, 1136, 1168])
        check!(16, n)();
}
