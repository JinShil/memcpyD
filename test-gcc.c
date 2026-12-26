// Measure GCC's built-in struct assignment with cold buffers.
// Match the cold-buffer workload in benchmarks/cold.d.
#define _POSIX_C_SOURCE 200809L

#include <cpuid.h>
#include <emmintrin.h>
#include <errno.h>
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
    #define SIZES(X) \
        X(16) X(32) X(48) X(64) X(80) X(96) X(112) X(128) \
        X(144) X(160) X(176) X(192) X(208) X(224) X(240) X(256) \
        X(272) X(288) X(304) X(320) X(336) X(352) X(368) X(384) \
        X(400) X(416) X(432) X(448) X(464) X(480) X(496) X(512) \
        X(528) X(544) X(560) X(576) X(592) X(608) X(624) X(640) \
        X(656) X(672) X(688) X(704) X(720) X(736) X(752) X(768) \
        X(784) X(800) X(816) X(832) X(848) X(864) X(880) X(896) \
        X(912) X(928) X(944) X(960) X(976) X(992) X(1008) X(1024) \
        X(1040) X(1056) X(1152) X(2032) X(2048) X(2064) \
        X(4096) X(8192) X(16384) X(65536) X(262144) X(2097152) X(15728640) X(16777200) X(16777216) X(16777232) X(16908288) \
        X(17301504) X(17825776) X(17825792) X(17825808) X(18874368) X(19922944) X(20971504) X(20971520) X(20971536) \
        X(22020096) X(23068672) X(24117248) X(25165808) X(25165824) X(25165840) \
        X(27262976) X(28311552) X(29360112) X(29360128) X(29360144) \
        X(30408704) X(31457264) X(31457280) X(31457296) X(32505856) \
        X(33554176) X(33554416) X(33554432) X(33554448)
#elif defined(BenchmarkAlign32)
    enum { alignment = 32 };
    #define SIZES(X) \
        X(32) X(64) X(96) X(128) X(160) X(192) X(224) X(256) \
        X(288) X(320) X(352) X(384) X(416) X(448) X(480) X(512) \
        X(544) X(576) X(608) X(640) X(672) X(704) X(736) X(768) \
        X(800) X(832) X(864) X(896) X(928) X(960) X(992) X(1024) \
        X(1056) X(1152) X(2016) X(2048) X(2080) \
        X(4096) X(8192) X(16384) X(65536) X(262144) X(2097152) X(15728640) X(16777184) X(16777216) X(16777248) X(16908288) \
        X(17301504) X(17825760) X(17825792) X(17825824) X(18874368) X(19922944) X(20971488) X(20971520) X(20971552) \
        X(22020096) X(23068672) X(24117248) X(25165792) X(25165824) X(25165856) \
        X(27262976) X(28311552) X(29360096) X(29360128) X(29360160) \
        X(30408704) X(31457248) X(31457280) X(31457312) X(32505856) \
        X(33554176) X(33554400) X(33554432) X(33554464)
#else
    enum { alignment = 1 };
    // Expand decimal prefixes to give each fixed-size assignment a distinct name.
    #define TEN(X, p) X(p##0) X(p##1) X(p##2) X(p##3) X(p##4) X(p##5) X(p##6) X(p##7) X(p##8) X(p##9)
    #define HUNDRED(X, p) \
        TEN(X, p##0) TEN(X, p##1) TEN(X, p##2) TEN(X, p##3) TEN(X, p##4) \
        TEN(X, p##5) TEN(X, p##6) TEN(X, p##7) TEN(X, p##8) TEN(X, p##9)
    #define SIZES(X) \
        X(1) X(2) X(3) X(4) X(5) X(6) X(7) X(8) X(9) \
        TEN(X, 1) TEN(X, 2) TEN(X, 3) TEN(X, 4) TEN(X, 5) TEN(X, 6) TEN(X, 7) TEN(X, 8) TEN(X, 9) \
        HUNDRED(X, 1) HUNDRED(X, 2) HUNDRED(X, 3) HUNDRED(X, 4) HUNDRED(X, 5) \
        HUNDRED(X, 6) HUNDRED(X, 7) HUNDRED(X, 8) HUNDRED(X, 9) \
        TEN(X, 100) TEN(X, 101) X(1020) X(1021) X(1022) X(1023) X(1024) \
        X(1025) X(1055) X(1056) X(1057) X(1151) X(1152) X(1153) \
        X(2047) X(2048) X(2049) X(4096) X(8192) X(16384) X(32768) X(65536) X(131072) \
        X(262144) X(524288) X(1048576) X(2097151) X(2097152) X(2097153) X(4194304) X(8388608) \
        /* Sample both sides of the former 17 and 20 MiB cutoffs. */ \
        X(12582912) X(14680064) X(15728640) X(16252928) X(16777215) X(16777216) X(16777217) X(16908288) \
        X(17039360) X(17301504) X(17563648) \
        X(17825791) X(17825792) X(17825793) X(17825855) X(17826047) X(17826048) X(17826049) \
        X(18350080) X(18874368) X(19398656) X(19922944) X(20447232) X(20971519) X(20971520) X(20971521) \
        X(22020096) X(23068672) X(24117248) \
        X(25165823) X(25165824) X(25165825) X(25165887) X(25166079) X(25166080) X(25166081) \
        X(27262976) X(28311552) X(29360127) X(29360128) X(29360129) \
        X(30408704) X(31457279) X(31457280) X(31457281) X(32505856) \
        X(33554176) X(33554431) X(33554432) X(33554433) X(67108864) \
        X(134217728) X(268435456) X(536870912) X(1073741824) \
        /* Check both sides of the signed 32-bit limit. */ \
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

static void test(size_t bytes, TimeBatch assign, bool average, FILE *offsetFile)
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
            if (offsetFile)
                fprintf(offsetFile, "%zu %g\n", bytes, throughput);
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

// Parse one positive byte count and leave the separator for the caller.
static size_t parseSize(const char *text, char **end)
{
    if (*text < '0' || *text > '9')
        return 0;
    errno = 0;
    const unsigned long long value = strtoull(text, end, 10);
    return errno || value > SIZE_MAX ? 0 : (size_t)value;
}

int main(int argc, char **argv)
{
    bool average = false, filtered = false;
    size_t first = 1, last = SIZE_MAX;
    const char *offsets = NULL;
    for (int i = 1; i < argc; ++i)
    {
        const char *arg = argv[i];
        char *end;
        if (!average && strcmp(arg, "average") == 0)
            average = true;
        else if (!offsets && strncmp(arg, "--offsets=", 10) == 0)
            offsets = arg + 10;
        else if (!filtered && strncmp(arg, "--range=", 8) == 0)
        {
            first = parseSize(arg + 8, &end);
            if (!first || *end != ':')
                goto usage;
            last = parseSize(end + 1, &end);
            if (last < first || *end)
                goto usage;
            filtered = true;
        }
        else if (!filtered && average)
        {
            first = last = parseSize(arg, &end);
            if (!first || *end)
                goto usage;
            filtered = true;
        }
        else
            goto usage;
    }

    FILE *offsetFile = NULL;
    if (offsets)
    {
        offsetFile = fopen(offsets, "w");
        if (!offsetFile)
        {
            perror("offset file");
            return EXIT_FAILURE;
        }
        fputs("size(bytes) assignGCC(GB/s)\n", offsetFile);
    }
    requireCacheFlush();
    srand((unsigned)time(NULL));
    puts("size(bytes) assignGCC(GB/s)");
    fflush(stdout);

    // Only dispatch selected sizes. Each function still assigns a fixed-size struct.
    #define ENTRY(n) {n, assign##n},
    static const struct { size_t bytes; TimeBatch assign; } cases[] = { SIZES(ENTRY) };
    #undef ENTRY
    bool measured = false;
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i)
    {
        const size_t n = cases[i].bytes;
        if (first <= n && n <= last)
        {
            test(n, cases[i].assign, average, offsetFile);
            measured = true;
        }
    }
    if (offsetFile && fclose(offsetFile) != 0)
    {
        perror("offset file");
        return EXIT_FAILURE;
    }
    if (!measured)
    {
        fputs("No compiled size matches the requested range\n", stderr);
        return EXIT_FAILURE;
    }
    return 0;

usage:
    fputs("Usage: driver [average [bytes]] [--range=FIRST:LAST] [--offsets=file]\n", stderr);
    return EXIT_FAILURE;
}
