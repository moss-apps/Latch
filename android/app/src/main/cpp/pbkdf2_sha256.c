#include "pbkdf2_sha256.h"

#include <stdlib.h>
#include <string.h>

#if defined(__aarch64__)
#include <sys/auxv.h>
#ifndef HWCAP_SHA2
#define HWCAP_SHA2 (1u << 6)
#endif
extern void latch_sha256_compress_armv8(uint32_t state[8], const uint8_t block[64]);
#endif

static const uint32_t K[64] = {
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

static inline uint32_t rotr(uint32_t x, unsigned n) {
    return (x >> n) | (x << (32 - n));
}

static inline uint32_t load_be32(const uint8_t *p) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static inline void store_be32(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v >> 24);
    p[1] = (uint8_t)(v >> 16);
    p[2] = (uint8_t)(v >> 8);
    p[3] = (uint8_t)v;
}

static void compress_portable(uint32_t state[8], const uint8_t block[64]) {
    uint32_t w[64];
    for (int i = 0; i < 16; i++) w[i] = load_be32(block + i * 4);
    for (int i = 16; i < 64; i++) {
        uint32_t s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3);
        uint32_t s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10);
        w[i] = w[i - 16] + s0 + w[i - 7] + s1;
    }
    uint32_t a = state[0], b = state[1], c = state[2], d = state[3];
    uint32_t e = state[4], f = state[5], g = state[6], h = state[7];
    for (int i = 0; i < 64; i++) {
        uint32_t S1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25);
        uint32_t ch = (e & f) ^ (~e & g);
        uint32_t t1 = h + S1 + ch + K[i] + w[i];
        uint32_t S0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22);
        uint32_t maj = (a & b) ^ (a & c) ^ (b & c);
        uint32_t t2 = S0 + maj;
        h = g; g = f; f = e; e = d + t1;
        d = c; c = b; b = a; a = t1 + t2;
    }
    state[0] += a; state[1] += b; state[2] += c; state[3] += d;
    state[4] += e; state[5] += f; state[6] += g; state[7] += h;
}

static inline int sha2_available(void) {
#if defined(__aarch64__)
    return (getauxval(AT_HWCAP) & HWCAP_SHA2) != 0;
#else
    return 0;
#endif
}

static inline void compress(uint32_t state[8], const uint8_t block[64], int hw) {
#if defined(__aarch64__)
    if (hw) {
        latch_sha256_compress_armv8(state, block);
        return;
    }
#else
    (void)hw;
#endif
    compress_portable(state, block);
}

typedef struct {
    uint32_t h[8];
    uint8_t buf[64];
    size_t buf_len;
    uint64_t total_len;
} sha256_ctx;

static const uint32_t H0[8] = {
    0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
    0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
};

static void sha256_init(sha256_ctx *c) {
    memcpy(c->h, H0, sizeof(H0));
    c->buf_len = 0;
    c->total_len = 0;
}

static void sha256_update(sha256_ctx *c, const uint8_t *data, size_t len, int hw) {
    c->total_len += len;
    while (len > 0) {
        size_t take = 64 - c->buf_len;
        if (take > len) take = len;
        memcpy(c->buf + c->buf_len, data, take);
        c->buf_len += take;
        data += take;
        len -= take;
        if (c->buf_len == 64) {
            compress(c->h, c->buf, hw);
            c->buf_len = 0;
        }
    }
}

static void sha256_final(sha256_ctx *c, uint8_t out[32], int hw) {
    uint64_t bits = c->total_len * 8;
    c->buf[c->buf_len++] = 0x80;
    if (c->buf_len > 56) {
        memset(c->buf + c->buf_len, 0, 64 - c->buf_len);
        compress(c->h, c->buf, hw);
        c->buf_len = 0;
    }
    memset(c->buf + c->buf_len, 0, 56 - c->buf_len);
    for (int i = 0; i < 8; i++) {
        c->buf[56 + i] = (uint8_t)(bits >> (56 - 8 * i));
    }
    compress(c->h, c->buf, hw);
    for (int i = 0; i < 8; i++) store_be32(out + i * 4, c->h[i]);
}

static void sha256_hash(const uint8_t *data, size_t len, uint8_t out[32], int hw) {
    sha256_ctx c;
    sha256_init(&c);
    sha256_update(&c, data, len, hw);
    sha256_final(&c, out, hw);
}

typedef struct {
    sha256_ctx ipad;
    sha256_ctx opad;
} hmac_key;

static void hmac_key_init(hmac_key *k, const uint8_t *key, size_t key_len, int hw) {
    uint8_t key_block[64];
    memset(key_block, 0, sizeof(key_block));
    if (key_len > 64) {
        sha256_hash(key, key_len, key_block, hw);
    } else if (key_len > 0) {
        memcpy(key_block, key, key_len);
    }
    uint8_t pad[64];
    for (int i = 0; i < 64; i++) pad[i] = key_block[i] ^ 0x36;
    sha256_init(&k->ipad);
    sha256_update(&k->ipad, pad, 64, hw);
    for (int i = 0; i < 64; i++) pad[i] = key_block[i] ^ 0x5c;
    sha256_init(&k->opad);
    sha256_update(&k->opad, pad, 64, hw);
    memset(key_block, 0, sizeof(key_block));
    memset(pad, 0, sizeof(pad));
}

/* Full HMAC over an arbitrary message. */
static void hmac_compute(const hmac_key *k, const uint8_t *msg, size_t len,
                         uint8_t out[32], int hw) {
    sha256_ctx inner = k->ipad;
    sha256_update(&inner, msg, len, hw);
    uint8_t digest[32];
    sha256_final(&inner, digest, hw);
    sha256_ctx outer = k->opad;
    sha256_update(&outer, digest, 32, hw);
    sha256_final(&outer, out, hw);
    memset(digest, 0, sizeof(digest));
}

/* Fast HMAC over exactly 32 bytes, where ipad/opad already consumed one
 * 64-byte block. Both inner and outer final blocks are a single 64-byte block. */
static inline void hmac_compute_32(const hmac_key *k, const uint8_t in[32],
                                   uint8_t out[32], int hw) {
    uint8_t block[64];
    uint32_t st[8];

    memcpy(block, in, 32);
    memset(block + 32, 0, 32);
    block[32] = 0x80;
    block[62] = 0x03; /* (64 + 32) * 8 = 768 bits = 0x300 */

    memcpy(st, k->ipad.h, sizeof(st));
    compress(st, block, hw);
    for (int i = 0; i < 8; i++) store_be32(block + i * 4, st[i]);

    memset(block + 32, 0, 32);
    block[32] = 0x80;
    block[62] = 0x03;

    memcpy(st, k->opad.h, sizeof(st));
    compress(st, block, hw);
    for (int i = 0; i < 8; i++) store_be32(out + i * 4, st[i]);
}

static void secure_zero(void *p, size_t n) {
    volatile uint8_t *v = (volatile uint8_t *)p;
    while (n--) *v++ = 0;
}

int latch_pbkdf2_hmac_sha256(const uint8_t *password, size_t password_len,
                             const uint8_t *salt, size_t salt_len,
                             uint32_t iterations, uint32_t output_len,
                             uint8_t *out) {
    if (iterations == 0 || output_len == 0 || out == NULL) return -1;
    if (password == NULL && password_len != 0) return -1;
    if (salt == NULL && salt_len != 0) return -1;
    if (salt_len > (SIZE_MAX - 4)) return -1;

    int hw = sha2_available();
    hmac_key key;
    hmac_key_init(&key, password, password_len, hw);

    uint8_t *salt_block = (uint8_t *)malloc(salt_len + 4);
    if (salt_block == NULL) {
        secure_zero(&key, sizeof(key));
        return -1;
    }
    if (salt_len > 0) memcpy(salt_block, salt, salt_len);

    uint32_t blocks = (output_len / 32u) + (output_len % 32u != 0u ? 1u : 0u);
    for (uint32_t block_index = 1; block_index <= blocks; block_index++) {
        salt_block[salt_len] = (uint8_t)(block_index >> 24);
        salt_block[salt_len + 1] = (uint8_t)(block_index >> 16);
        salt_block[salt_len + 2] = (uint8_t)(block_index >> 8);
        salt_block[salt_len + 3] = (uint8_t)block_index;

        uint8_t u[32];
        uint8_t t[32];
        hmac_compute(&key, salt_block, salt_len + 4, u, hw);
        memcpy(t, u, 32);
        for (uint32_t i = 1; i < iterations; i++) {
            hmac_compute_32(&key, u, u, hw);
            for (int j = 0; j < 32; j++) t[j] ^= u[j];
        }
        uint32_t offset = (block_index - 1u) * 32u;
        uint32_t take = output_len - offset;
        if (take > 32u) take = 32u;
        memcpy(out + offset, t, take);
        secure_zero(u, sizeof(u));
        secure_zero(t, sizeof(t));
    }

    secure_zero(salt_block, salt_len + 4);
    free(salt_block);
    secure_zero(&key, sizeof(key));
    return 0;
}

int latch_pbkdf2_selftest(void) {
    static const uint8_t expected[32] = {
        0x12,0x0f,0xb6,0xcf,0xfc,0xf8,0xb3,0x2c,0x43,0xe7,0x22,0x52,0x56,0xc4,0xf8,0x37,
        0xa8,0x65,0x48,0xc9,0x2c,0xcc,0x35,0x48,0x08,0x05,0x98,0x7c,0xb7,0x0b,0xe1,0x7b
    };
    uint8_t out[32];
    if (latch_pbkdf2_hmac_sha256((const uint8_t *)"password", 8,
                                 (const uint8_t *)"salt", 4, 1, 32, out) != 0) {
        return -1;
    }
    uint8_t diff = 0;
    for (int i = 0; i < 32; i++) diff |= out[i] ^ expected[i];
    secure_zero(out, sizeof(out));
    return diff == 0 ? 0 : -1;
}
