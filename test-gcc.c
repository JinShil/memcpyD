// Measure GCC's built-in struct assignment with cold buffers.
// Match the cold-buffer workload in benchmarks/cold.d.
#define _POSIX_C_SOURCE 200809L

#include <cpuid.h>
#include <emmintrin.h>
#include <stdalign.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

enum { cacheLineBytes = 64, maxPairs = 256 };

#if defined(BenchmarkAlign16)
    enum { alignment = 16 };
    #define SIZES(X) X(32) X(64) X(96) X(128) X(256) X(272) X(1008) X(1024) \
        X(1040) X(1056) X(1152) X(2048) X(4096) X(25165808) X(25165824) X(25165840)
#elif defined(BenchmarkAlign32)
    enum { alignment = 32 };
    #define SIZES(X) X(32) X(64) X(96) X(128) X(256) X(288) X(992) X(1024) \
        X(1056) X(1152) X(2048) X(4096) X(25165792) X(25165824) X(25165856)
#else
    enum { alignment = 1 };
    #define SIZES(X) \
        X(1)   X(2)   X(3)   X(4)   X(5)   X(6)   X(7)   X(8)   \
        X(9)   X(10)  X(11)  X(12)  X(13)  X(14)  X(15)  X(16)  \
        X(17)  X(18)  X(19)  X(20)  X(21)  X(22)  X(23)  X(24)  \
        X(25)  X(26)  X(27)  X(28)  X(29)  X(30)  X(31)  X(32)  \
        X(33)  X(34)  X(35)  X(36)  X(37)  X(38)  X(39)  X(40)  \
        X(41)  X(42)  X(43)  X(44)  X(45)  X(46)  X(47)  X(48)  \
        X(49)  X(50)  X(51)  X(52)  X(53)  X(54)  X(55)  X(56)  \
        X(57)  X(58)  X(59)  X(60)  X(61)  X(62)  X(63)  X(64)  \
        X(65)  X(66)  X(67)  X(68)  X(69)  X(70)  X(71)  X(72)  \
        X(73)  X(74)  X(75)  X(76)  X(77)  X(78)  X(79)  X(80)  \
        X(81)  X(82)  X(83)  X(84)  X(85)  X(86)  X(87)  X(88)  \
        X(89)  X(90)  X(91)  X(92)  X(93)  X(94)  X(95)  X(96)  \
        X(97)  X(98)  X(99)  X(100) X(101) X(102) X(103) X(104) \
        X(105) X(106) X(107) X(108) X(109) X(110) X(111) X(112) \
        X(113) X(114) X(115) X(116) X(117) X(118) X(119) X(120) \
        X(121) X(122) X(123) X(124) X(125) X(126) X(127) X(128) \
        X(129) X(132) X(137) X(159) X(160) X(192) X(224) X(255) X(256) \
        X(257) X(258) X(260) X(264) X(272) X(273) X(287) X(288) \
        X(383) X(384) X(385) X(511) X(512) X(513) \
        X(1023) X(1024) X(1025) X(1055) X(1056) X(1057) X(1151) X(1152) X(1153) \
        X(2048) X(4096) X(8192) X(16384) X(32768) X(65536) X(131072) X(262144) X(524288) \
        X(1048576) X(2097152) X(4194304) X(8388608) X(16777216) X(18874368) X(20971520) \
        /* 24 MiB streaming transition and 256-byte loop tails. */ \
        X(25165823) X(25165824) X(25165825) X(25165887) X(25166079) X(25166080) X(25166081) \
        X(29360128) X(33554432) X(67108864) X(134217728) X(268435456) X(536870912) X(1073741824) \
        /* 2 GiB REP MOVSB transition. */ \
        X(2147483647) X(2147483648) X(2147483649)
#endif

typedef struct
{
    void *dst;
    void *src;
} CopyPair;

static void requireCacheFlush(void)
{
    unsigned eax, ebx, ecx, edx;
    if (!__get_cpuid(1, &eax, &ebx, &ecx, &edx) || !(edx & (1u << 19)) ||
        ((ebx >> 8) & 0xff) * 8 != cacheLineBytes)
    {
        fputs("The cold-memory benchmark requires CLFLUSH with 64-byte cache lines\n", stderr);
        exit(EXIT_FAILURE);
    }
}

static void flushLines(const void *address, size_t bytes)
{
    const uintptr_t start = (uintptr_t)address;
    // Keep the original end so a partial last line is also flushed.
    for (uintptr_t line = start & ~(uintptr_t)(cacheLineBytes - 1);
         line < start + bytes; line += cacheLineBytes)
        _mm_clflush((const void *)line);
}

static uint64_t nowNanos(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0)
    {
        perror("clock_gettime");
        exit(EXIT_FAILURE);
    }
    return (uint64_t)ts.tv_sec * 1000000000 + (uint64_t)ts.tv_nsec;
}

typedef uint64_t (*TimeBatch)(const CopyPair *pairs, size_t count);

// Start the clock inside each specialized batch. This keeps the dispatch
// outside the measurement and gives GCC a constant size for every copy.
#define DEFINE_BATCH(n)                                                     \
    typedef struct { alignas(alignment) unsigned char x[n]; } S##n;         \
    _Static_assert(sizeof(S##n) == n && alignof(S##n) == alignment,         \
                   "Unexpected struct size or alignment");                  \
    static uint64_t assign##n(const CopyPair *pairs, size_t count)          \
    {                                                                       \
        const uint64_t before = nowNanos();                                 \
        for (size_t i = 0; i < count; ++i)                                  \
        {                                                                   \
            S##n *dst = pairs[i].dst;                                       \
            const S##n *src = pairs[i].src;                                 \
            *dst = *src;                                                    \
        }                                                                   \
        _mm_mfence();                                                       \
        return nowNanos() - before;                                         \
    }

SIZES(DEFINE_BATCH)

static double benchmark(const CopyPair *pairs, size_t count, size_t bytes,
                        TimeBatch timeBatch, const unsigned char *originals)
{
    for (size_t i = 0; i < count; ++i)
    {
        memcpy(pairs[i].src, originals + i * bytes, bytes);
        memset(pairs[i].dst, 0, bytes);
    }

    uint64_t copied = 0, elapsed = 0;
    _mm_mfence();
    const uint64_t start = nowNanos();
    do
    {
        for (size_t i = 0; i < count; ++i)
        {
            flushLines(pairs[i].src, bytes);
            flushLines(pairs[i].dst, bytes);
        }
        _mm_mfence();

        elapsed += timeBatch(pairs, count);
        copied += count * bytes;
    }
    while (nowNanos() - start < 200000000); // 200 ms including cache preparation

    for (size_t i = 0; i < count; ++i)
    {
        const unsigned char *original = originals + i * bytes;
        if (memcmp(pairs[i].src, original, bytes) || memcmp(pairs[i].dst, original, bytes))
        {
            fprintf(stderr, "assignGCC failed verification at %zu bytes, pair %zu\n", bytes, i);
            exit(EXIT_FAILURE);
        }
    }
    return (double)copied / (double)elapsed;
}

static void init(void *address, size_t bytes)
{
    unsigned char *data = address;
    // Use the same nonzero reference bytes as the D drivers.
    for (size_t i = 0; i < bytes / sizeof(uint64_t); ++i)
        ((uint64_t *)data)[i] = (i + 1) * UINT64_C(0x9E3779B97F4A7C15) | UINT64_C(0x0101010101010101);
    for (size_t i = bytes & ~(size_t)7; i < bytes; ++i)
        data[i] = (unsigned char)(i | 1);
}

static void printRow(size_t bytes, double throughput)
{
    printf("%zu %g\n", bytes, throughput);
    fflush(stdout);
}

static void test(size_t bytes, TimeBatch assign, bool average)
{
    static const size_t offsets[] = {
        0, alignment, alignment == 1 ? 32 : 2 * alignment, alignment == 1 ? 63 : 3 * alignment
    };
    enum { numOffsets = sizeof(offsets) / sizeof(offsets[0]) };
    const size_t limit = (1u << 20) / bytes;
    // A single object can exceed the normal 1 MiB batch budget.
    const size_t count = limit == 0 ? 1 : limit < maxPairs ? limit : maxPairs;
    // Each slot starts on a cache line and leaves a spare line at the end.
    const size_t slot = bytes + offsets[numOffsets - 1] + cacheLineBytes;
    const size_t stride = (slot + cacheLineBytes - 1) / cacheLineBytes * cacheLineBytes;
    // Match the D harness's buffer order and distance, including the
    // relative page offsets of source and destination for large copies.
    const size_t span = count * stride;
    unsigned char *dst = aligned_alloc(cacheLineBytes, 3 * span);
    if (!dst)
    {
        perror("benchmark allocation");
        exit(EXIT_FAILURE);
    }

    unsigned char *src = dst + span;
    unsigned char *originals = src + span;
    init(originals, count * bytes);
    CopyPair pairs[maxPairs];
    double total = 0;
    for (size_t d = 0; d < numOffsets; ++d)
    {
        for (size_t s = 0; s < numOffsets; ++s)
        {
            for (size_t i = 0; i < count; ++i)
            {
                pairs[i].dst = dst + i * stride + offsets[d];
                pairs[i].src = src + i * stride + offsets[s];
            }
            // Shuffle to reduce prefetching of later pairs.
            for (size_t i = count; i > 1; --i)
            {
                const size_t j = (size_t)rand() % i;
                const CopyPair tmp = pairs[j];
                pairs[j] = pairs[i - 1];
                pairs[i - 1] = tmp;
            }

            const double throughput = benchmark(pairs, count, bytes, assign, originals);
            if (average)
                total += throughput;
            else
                printRow(bytes, throughput);
        }
    }
    if (average)
    {
        const size_t combinations = numOffsets * numOffsets;
        printRow(bytes, total / (double)combinations);
    }

    free(dst);
}

int main(int argc, char **argv)
{
    if (argc > 3)
    {
        fputs("Usage: driver [average [bytes]]\n", stderr);
        return EXIT_FAILURE;
    }
    requireCacheFlush();
    srand((unsigned)time(NULL));
    puts("size(bytes) assignGCC(GB/s)");
    fflush(stdout);

    const bool average = argc >= 2;
    // The decimal literals also serve as exact filters for a single size.
    bool measured = false;
    #define RUN(n) if (argc < 3 || strcmp(argv[2], #n) == 0) { test(n, assign##n, average); measured = true; }
    SIZES(RUN)
    #undef RUN
    if (!measured)
    {
        fputs("Requested size is not included in this build\n", stderr);
        return EXIT_FAILURE;
    }
    return 0;
}
