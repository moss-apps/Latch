#include <stdint.h>
#if defined(__aarch64__)
#include <arm_neon.h>

/* ARMv8 SHA-256 compression using the optional Crypto Extensions.
 * This file is compiled with -march=armv8-a+crypto; pbkdf2_sha256.c checks
 * HWCAP_SHA2 at runtime before calling it. */

static const uint32_t K32[64] = {
    0x428a2f98u, 0x71374491u, 0xb5c0fbcfu, 0xe9b5dba5u,
    0x3956c25bu, 0x59f111f1u, 0x923f82a4u, 0xab1c5ed5u,
    0xd807aa98u, 0x12835b01u, 0x243185beu, 0x550c7dc3u,
    0x72be5d74u, 0x80deb1feu, 0x9bdc06a7u, 0xc19bf174u,
    0xe49b69c1u, 0xefbe4786u, 0x0fc19dc6u, 0x240ca1ccu,
    0x2de92c6fu, 0x4a7484aau, 0x5cb0a9dcu, 0x76f988dau,
    0x983e5152u, 0xa831c66du, 0xb00327c8u, 0xbf597fc7u,
    0xc6e00bf3u, 0xd5a79147u, 0x06ca6351u, 0x14292967u,
    0x27b70a85u, 0x2e1b2138u, 0x4d2c6dfcu, 0x53380d13u,
    0x650a7354u, 0x766a0abbu, 0x81c2c92eu, 0x92722c85u,
    0xa2bfe8a1u, 0xa81a664bu, 0xc24b8b70u, 0xc76c51a3u,
    0xd192e819u, 0xd6990624u, 0xf40e3585u, 0x106aa070u,
    0x19a4c116u, 0x1e376c08u, 0x2748774cu, 0x34b0bcb5u,
    0x391c0cb3u, 0x4ed8aa4au, 0x5b9cca4fu, 0x682e6ff3u,
    0x748f82eeu, 0x78a5636fu, 0x84c87814u, 0x8cc70208u,
    0x90befffau, 0xa4506cebu, 0xbef9a3f7u, 0xc67178f2u
};

void latch_sha256_compress_armv8(uint32_t state[8], const uint8_t block[64]) {
    uint32x4_t abcd = vld1q_u32(state);
    uint32x4_t efgh = vld1q_u32(state + 4);
    uint32x4_t abcd_orig = abcd;
    uint32x4_t efgh_orig = efgh;

    uint32x4_t s0 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(block)));
    uint32x4_t s1 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(block + 16)));
    uint32x4_t s2 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(block + 32)));
    uint32x4_t s3 = vreinterpretq_u32_u8(vrev32q_u8(vld1q_u8(block + 48)));

    uint32x4_t tmp, prev;
#define ROUND4(S, KD) do { \
        tmp = vaddq_u32((S), vld1q_u32(KD)); \
        prev = abcd; \
        abcd = vsha256hq_u32(prev, efgh, tmp); \
        efgh = vsha256h2q_u32(efgh, prev, tmp); \
    } while (0)

    ROUND4(s0, K32 + 0);
    ROUND4(s1, K32 + 4);
    ROUND4(s2, K32 + 8);
    ROUND4(s3, K32 + 12);

    for (int t = 16; t < 64; t += 16) {
        s0 = vsha256su1q_u32(vsha256su0q_u32(s0, s1), s2, s3);
        ROUND4(s0, K32 + t);
        s1 = vsha256su1q_u32(vsha256su0q_u32(s1, s2), s3, s0);
        ROUND4(s1, K32 + t + 4);
        s2 = vsha256su1q_u32(vsha256su0q_u32(s2, s3), s0, s1);
        ROUND4(s2, K32 + t + 8);
        s3 = vsha256su1q_u32(vsha256su0q_u32(s3, s0), s1, s2);
        ROUND4(s3, K32 + t + 12);
    }
#undef ROUND4

    abcd = vaddq_u32(abcd, abcd_orig);
    efgh = vaddq_u32(efgh, efgh_orig);
    vst1q_u32(state, abcd);
    vst1q_u32(state + 4, efgh);
}
#endif
