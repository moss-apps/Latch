#ifndef LATCH_PBKDF2_SHA256_H
#define LATCH_PBKDF2_SHA256_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Returns 0 on success, -1 on invalid arguments/allocation failure.
 * password/salt are raw UTF-8/bytes. Derives output_len bytes. */
int latch_pbkdf2_hmac_sha256(const uint8_t *password, size_t password_len,
                             const uint8_t *salt, size_t salt_len,
                             uint32_t iterations, uint32_t output_len,
                             uint8_t *out);

/* Runs a known-answer self-test using the runtime-selected backend. */
int latch_pbkdf2_selftest(void);

#ifdef __cplusplus
}
#endif

#endif
