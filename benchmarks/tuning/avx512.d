/// Benchmark-only streaming loops for the vector width comparison.
module benchmarks.tuning.avx512;

/// Call once before timing. AVX-512F needs OS support for the mask and
/// high vector registers in addition to AVX's XMM and YMM state.
bool supports512()
{
    import core.cpuid : avx, avx512f;

    if (!avx || !avx512f) return false;
    uint xcr0;
    asm
    {
        xor ECX, ECX;
        xgetbv;
        mov xcr0, EAX;
    }
    return (xcr0 & 0xE6) == 0xE6;
}

/// Force streaming for the benchmark even at sizes where memcpyD uses cached stores.
void copyStreamingAVX(T)(ref T dst, const ref T src)
{
    pragma(inline, true);
    stream!(T.sizeof, 128, false)(&dst, &src);
}

/// The caller must check supports512() before running the comparison.
void copy512(T)(ref T dst, const ref T src)
{
    pragma(inline, true);
    stream!(T.sizeof, 128, true)(&dst, &src);
}

void copyWideY(T)(ref T dst, const ref T src)
{
    pragma(inline, true);
    stream!(T.sizeof, 256, false)(&dst, &src);
}

void copyWideZ(T)(ref T dst, const ref T src)
{
    pragma(inline, true);
    stream!(T.sizeof, 256, true)(&dst, &src);
}

// Match copyStreaming in memcpyd.d. The width test changes only the
// transfers. The second test also doubles the stride for both widths.
private void stream(size_t n, size_t stride, bool zmm)(void* dst, const(void)* src) pure nothrow @nogc
{
    static assert(stride == 128 || stride == 256);
    static assert(n >= 63 + stride);
    enum batchShift = stride == 128 ? 7 : 8;
    enum aheadShift = 12 - batchShift;
    enum ahead = 4096 / stride;
    enum mask = stride - 1;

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
        and RCX, -stride;
        lea R10, [RSI + RCX];
        lea R11, [RDI + RCX];

        // Reverse the batch order for the same buffer spacings as copyStreaming.
        mov R9, stride;
        mov RDX, RDI;
        sub RDX, RSI;
        mov EAX, EDX;
        and EAX, 0x1FFFFF;
        cmp EAX, 4096;
        jae forward;
        lea RSI, [R10 - stride];
        lea RDI, [R11 - stride];
        neg R9;
      forward:
        shr RCX, batchShift;
    }

    // Prefetch one batch 4 KiB ahead without crossing the source
    // boundary. Skip the hints near multiples of 32 MiB of separation.
    enum readAhead = n >= 2 * 1024 * 1024;
    static if (readAhead)
        asm pure nothrow @nogc
        {
            mov RAX, R9;
            shl RAX, aheadShift;
            add EDX, 16384;
            and EDX, 0x1FFFFFF;
            cmp EDX, 32768;
            mov EDX, ahead;
            cmovb RDX, RCX;
        }

  next:
    static if (readAhead)
    {
        asm pure nothrow @nogc
        {
            cmp RCX, RDX;
            jbe transfer;
            prefetcht0 [RSI + RAX];
            prefetcht0 [RSI + RAX + 64];
        }
        static if (stride == 256)
            asm pure nothrow @nogc
            {
                prefetcht0 [RSI + RAX + 128];
                prefetcht0 [RSI + RAX + 192];
            }
    }

  transfer:
    static if (zmm)
    {
        // DMD needs raw EVEX encodings for these instructions. The
        // compressed displacements count 64-byte vectors.
        asm pure nothrow @nogc
        {
            db 0x62, 0xE1, 0xFE, 0x48, 0x6F, 0x06;       // vmovdqu64 zmm16, [rsi]
            db 0x62, 0xE1, 0xFE, 0x48, 0x6F, 0x4E, 0x01; // vmovdqu64 zmm17, [rsi + 64]
        }
        static if (stride == 256)
            asm pure nothrow @nogc
            {
                db 0x62, 0xE1, 0xFE, 0x48, 0x6F, 0x56, 0x02; // vmovdqu64 zmm18, [rsi + 128]
                db 0x62, 0xE1, 0xFE, 0x48, 0x6F, 0x5E, 0x03; // vmovdqu64 zmm19, [rsi + 192]
            }
        asm pure nothrow @nogc
        {
            db 0x62, 0xE1, 0x7D, 0x48, 0xE7, 0x07;       // vmovntdq [rdi], zmm16
            db 0x62, 0xE1, 0x7D, 0x48, 0xE7, 0x4F, 0x01; // vmovntdq [rdi + 64], zmm17
        }
        static if (stride == 256)
            asm pure nothrow @nogc
            {
                db 0x62, 0xE1, 0x7D, 0x48, 0xE7, 0x57, 0x02; // vmovntdq [rdi + 128], zmm18
                db 0x62, 0xE1, 0x7D, 0x48, 0xE7, 0x5F, 0x03; // vmovntdq [rdi + 192], zmm19
            }
    }
    else
    {
        asm pure nothrow @nogc
        {
            vmovdqu YMM0, [RSI];
            vmovdqu YMM1, [RSI + 32];
            vmovdqu YMM2, [RSI + 64];
            vmovdqu YMM3, [RSI + 96];
        }
        static if (stride == 256)
            asm pure nothrow @nogc
            {
                vmovdqu YMM4, [RSI + 128];
                vmovdqu YMM5, [RSI + 160];
                vmovdqu YMM6, [RSI + 192];
                vmovdqu YMM7, [RSI + 224];
            }
        asm pure nothrow @nogc
        {
            vmovntdq [RDI], YMM0;
            vmovntdq [RDI + 32], YMM1;
            vmovntdq [RDI + 64], YMM2;
            vmovntdq [RDI + 96], YMM3;
        }
        static if (stride == 256)
            asm pure nothrow @nogc
            {
                vmovntdq [RDI + 128], YMM4;
                vmovntdq [RDI + 160], YMM5;
                vmovntdq [RDI + 192], YMM6;
                vmovntdq [RDI + 224], YMM7;
            }
    }

    asm pure nothrow @nogc
    {
        add RSI, R9;
        add RDI, R9;
        dec RCX;
        jnz next;

        // The saved tail follows the bulk even for a backwards loop.
        // Order the non-temporal stores before later caller stores.
        mov RSI, R10;
        mov RDI, R11;
        mov RCX, R8;
        and RCX, mask;
        rep;
        movsb;
        sfence;
        vzeroupper;
    }
}
