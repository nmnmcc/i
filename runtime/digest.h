// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_DIGEST_H
#define I_DIGEST_H
#include <stdint.h>
#include <stdlib.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
typedef CC_SHA256_CTX Digest;

static inline void digest_start(Digest *d) {
    if (!CC_SHA256_Init(d)) abort();
}

static inline void digest_update(Digest *d, const void *data, size_t size) {
    const uint8_t *bytes = data;
    while (size) {
        CC_LONG n = size > UINT32_MAX ? UINT32_MAX : (CC_LONG) size;
        if (!CC_SHA256_Update(d, bytes, n)) abort();
        bytes += n;
        size -= n;
    }
}

static inline void digest_finish(Digest *d, unsigned char out[32]) {
    if (!CC_SHA256_Final(out, d)) abort();
}
#else
#include <openssl/evp.h>
typedef EVP_MD_CTX *Digest;

static inline void digest_start(Digest *d) {
    *d = EVP_MD_CTX_new();
    if (!*d || !EVP_DigestInit_ex(*d, EVP_sha256(), NULL)) abort();
}

static inline void digest_update(Digest *d, const void *data, size_t size) {
    if (!EVP_DigestUpdate(*d, data, size)) abort();
}

static inline void digest_finish(Digest *d, unsigned char out[32]) {
    if (!EVP_DigestFinal_ex(*d, out, NULL)) abort();
    EVP_MD_CTX_free(*d);
}
#endif

static inline void digest_text(Digest *d, char text[33]) {
    static const char hex[] = "0123456789ABCDEF";
    unsigned char hash[32];
    digest_finish(d, hash);
    for (int i = 0; i < 16; i++) {
        text[2 * i] = hex[hash[i] >> 4];
        text[2 * i + 1] = hex[hash[i] & 15];
    }
    text[32] = 0;
}
#endif
