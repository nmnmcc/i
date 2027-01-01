// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#ifdef __APPLE__
#include <CommonCrypto/CommonCryptoError.h>
#include <CommonCrypto/CommonKeyDerivation.h>
#else
#include <openssl/evp.h>
#endif

I i_p_pbkdf2(I password, I salt, I iterations, I size, Services *s) {
    Bytes *key = (Bytes *) password, *input = (Bytes *) salt;
    int64_t rounds = i_to_int(iterations), length = i_to_int(size);
    i_drop(iterations);
    i_drop(size);
    if (rounds < 1 || rounds > INT32_MAX || key->length > INT32_MAX || input->length > INT32_MAX || length < 1 ||
        length > 64) {
        i_drop(password);
        i_drop(salt);
        return i_panic("Invalid parameters for PBKDF2.");
    }
    Bytes *out = (Bytes *) i_bytes(length);
#ifdef __APPLE__
    bool ok = CCKeyDerivationPBKDF(kCCPBKDF2, (const char *) key->bytes, key->length, input->bytes, input->length,
                                   kCCPRFHmacAlgSHA256, (uint32_t) rounds, out->bytes, length) == kCCSuccess;
#else
    bool ok = PKCS5_PBKDF2_HMAC((const char *) key->bytes, (int) key->length, input->bytes, (int) input->length,
                                (int) rounds, EVP_sha256(), (int) length, out->bytes) == 1;
#endif
    i_drop(password);
    i_drop(salt);
    if (ok) return (I) out;
    i_drop((I) out);
    return i_panic("Could not derive a key with PBKDF2.");
}
