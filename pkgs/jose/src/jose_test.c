// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <openssl/core_names.h>
#include <openssl/pem.h>
#include <stdlib.h>
#include <string.h>

static I pem(EVP_PKEY *key, bool private_key) {
    BIO *memory = BIO_new(BIO_s_mem());
    if (!memory || (private_key ? PEM_write_bio_PrivateKey(memory, key, NULL, NULL, 0, NULL, NULL)
                                : PEM_write_bio_PUBKEY(memory, key)) != 1)
        abort();
    char *data;
    long size = BIO_get_mem_data(memory, &data);
    I text = i_decode((uint8_t *) data, size);
    BIO_free(memory);
    return text;
}

static I parameter(EVP_PKEY *key, const char *name, int width) {
    BIGNUM *value = NULL;
    if (!EVP_PKEY_get_bn_param(key, name, &value)) abort();
    if (!width) width = BN_num_bytes(value);
    Bytes *bytes = (Bytes *) i_bytes(width);
    if (BN_bn2binpad(value, bytes->bytes, width) != width) abort();
    BN_free(value);
    return (I) bytes;
}

I jose_generate(I kind, Services *services) {
    char *family = i_c_string(kind);
    bool rsa = !strcmp(family, "RSA");
    EVP_PKEY *key =
        rsa ? EVP_PKEY_Q_keygen(NULL, NULL, "RSA", (size_t) 2048) : EVP_PKEY_Q_keygen(NULL, NULL, "EC", family);
    free(family);
    if (!key) return i_panic("Cannot make a test key.");
    int width = rsa ? 0 : (EVP_PKEY_get_bits(key) + 7) / 8;
    I result = i_set(i_shape(0, NULL, 4, 0, NULL));
    I_FIELD(result, 0) = pem(key, true);
    I_FIELD(result, 1) = pem(key, false);
    I_FIELD(result, 2) = parameter(key, rsa ? OSSL_PKEY_PARAM_RSA_N : OSSL_PKEY_PARAM_EC_PUB_X, width);
    I_FIELD(result, 3) = parameter(key, rsa ? OSSL_PKEY_PARAM_RSA_E : OSSL_PKEY_PARAM_EC_PUB_Y, width);
    EVP_PKEY_free(key);
    return result;
}
