// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <limits.h>
#include <openssl/core_names.h>
#include <openssl/err.h>
#include <openssl/param_build.h>
#include <openssl/pem.h>
#include <openssl/rsa.h>
#include <stdlib.h>
#include <string.h>

static void release_key(void *key) { EVP_PKEY_free(key); }

// Reading a key never asks the terminal for a passphrase.
static int no_password(char *buffer, int size, int writing, void *arg) { return -1; }

static EVP_PKEY *read_key(char *pem, bool signs) {
    if (!pem) return NULL;
    BIO *source = BIO_new_mem_buf(pem, -1);
    if (!source) return NULL;
    EVP_PKEY *key = NULL;
    if (!signs) key = PEM_read_bio_PUBKEY(source, NULL, no_password, NULL);
    if (!key) {
        BIO_reset(source);
        ERR_clear_error();
        key = PEM_read_bio_PrivateKey(source, NULL, no_password, NULL);
    }
    BIO_free(source);
    return key;
}

static const char *curve(EVP_PKEY *key) {
    char name[128];
    if (EVP_PKEY_get_group_name(key, name, sizeof name, NULL) <= 0) return NULL;
    switch (OBJ_txt2nid(name)) {
    case NID_X9_62_prime256v1:
        return "ES256";
    case NID_secp384r1:
        return "ES384";
    case NID_secp521r1:
        return "ES512";
    default:
        return NULL;
    }
}

I jose_read_pem(I text, I private_key, Services *services) {
    bool signs = private_key == i_true;
    i_drop(private_key);
    char *pem = i_c_string(text);
    EVP_PKEY *key = read_key(pem, signs);
    if (pem) OPENSSL_cleanse(pem, strlen(pem));
    free(pem);
    const char *family = NULL;
    const char *message = signs ? "This is not a private key of RSA or an elliptic curve in PEM."
                                : "This is not a key of RSA or an elliptic curve in PEM.";
    if (key && EVP_PKEY_is_a(key, "RSA")) {
        if (EVP_PKEY_get_bits(key) >= 2048)
            family = "RSA";
        else
            message = "An RSA key needs at least 2048 bits.";
    } else if (key && EVP_PKEY_is_a(key, "EC")) {
        family = curve(key);
        if (!family) message = "An elliptic curve must be P-256, P-384, or P-521.";
    }
    if (!family) EVP_PKEY_free(key);
    ERR_clear_error();
    I pair = i_set(i_shape(0, NULL, 2, 0, NULL));
    I_FIELD(pair, 0) = i_optional(family ? i_host(key, release_key) : 0);
    I_FIELD(pair, 1) = i_text(family ? family : message);
    return pair;
}

// Import only public parameters. Even a document containing additional
// private or symmetric key material cannot make a signing key here.
static EVP_PKEY *public_key(const char *family, Bytes *a, Bytes *b) {
    if (!family || a->length < 1 || b->length < 1 || a->length > INT_MAX || b->length > INT_MAX) return NULL;
    bool rsa = !strcmp(family, "RSA");
    OSSL_PARAM_BLD *builder = OSSL_PARAM_BLD_new();
    OSSL_PARAM *params = NULL;
    EVP_PKEY_CTX *context = NULL, *check = NULL;
    EVP_PKEY *key = NULL;
    BIGNUM *n = NULL, *e = NULL;
    unsigned char point[133];
    if (!builder) goto done;
    if (rsa) {
        n = BN_bin2bn(a->bytes, (int) a->length, NULL);
        e = BN_bin2bn(b->bytes, (int) b->length, NULL);
        if (!n || !e || BN_num_bits(n) < 2048 || !OSSL_PARAM_BLD_push_BN(builder, OSSL_PKEY_PARAM_RSA_N, n) ||
            !OSSL_PARAM_BLD_push_BN(builder, OSSL_PKEY_PARAM_RSA_E, e))
            goto done;
    } else {
        const char *name;
        int width;
        if (!strcmp(family, "ES256")) {
            name = "prime256v1";
            width = 32;
        } else if (!strcmp(family, "ES384")) {
            name = "secp384r1";
            width = 48;
        } else if (!strcmp(family, "ES512")) {
            name = "secp521r1";
            width = 66;
        } else
            goto done;
        if (a->length != width || b->length != width) goto done;
        point[0] = 4;
        memcpy(point + 1, a->bytes, width);
        memcpy(point + 1 + width, b->bytes, width);
        if (!OSSL_PARAM_BLD_push_utf8_string(builder, OSSL_PKEY_PARAM_GROUP_NAME, name, 0) ||
            !OSSL_PARAM_BLD_push_octet_string(builder, OSSL_PKEY_PARAM_PUB_KEY, point, 1 + 2 * width))
            goto done;
    }
    params = OSSL_PARAM_BLD_to_param(builder);
    context = EVP_PKEY_CTX_new_from_name(NULL, rsa ? "RSA" : "EC", NULL);
    if (!params || !context || EVP_PKEY_fromdata_init(context) <= 0 ||
        EVP_PKEY_fromdata(context, &key, EVP_PKEY_PUBLIC_KEY, params) <= 0 ||
        !(check = EVP_PKEY_CTX_new_from_pkey(NULL, key, NULL)) || EVP_PKEY_public_check(check) <= 0) {
        EVP_PKEY_free(key);
        key = NULL;
    }
done:
    EVP_PKEY_CTX_free(check);
    EVP_PKEY_CTX_free(context);
    OSSL_PARAM_free(params);
    OSSL_PARAM_BLD_free(builder);
    BN_free(n);
    BN_free(e);
    ERR_clear_error();
    return key;
}

I jose_read_public(I kind, I a, I b, Services *services) {
    char *family = i_c_string(kind);
    EVP_PKEY *key = public_key(family, (Bytes *) a, (Bytes *) b);
    free(family);
    i_drop(a);
    i_drop(b);
    return i_optional(key ? i_host(key, release_key) : 0);
}

// OpenSSL returns a DER sequence. JWS uses two unsigned integers of the
// curve's fixed width (including 66 bytes for each integer on P-521).
static I jose_form(Bytes *der, int width) {
    const unsigned char *p = der->bytes;
    ECDSA_SIG *sig = d2i_ECDSA_SIG(NULL, &p, der->length);
    if (!sig) return 0;
    Bytes *result = (Bytes *) i_bytes(2 * width);
    if (BN_bn2binpad(ECDSA_SIG_get0_r(sig), result->bytes, width) != width ||
        BN_bn2binpad(ECDSA_SIG_get0_s(sig), result->bytes + width, width) != width) {
        i_drop((I) result);
        result = NULL;
    }
    ECDSA_SIG_free(sig);
    return (I) result;
}

static int der_form(Bytes *raw, int width, unsigned char *buffer) {
    if (raw->length != 2 * width) return 0;
    ECDSA_SIG *sig = ECDSA_SIG_new();
    BIGNUM *r = BN_bin2bn(raw->bytes, width, NULL);
    BIGNUM *s = BN_bin2bn(raw->bytes + width, width, NULL);
    int size = 0;
    if (sig && r && s && ECDSA_SIG_set0(sig, r, s))
        size = i2d_ECDSA_SIG(sig, &buffer);
    else {
        BN_free(r);
        BN_free(s);
    }
    ECDSA_SIG_free(sig);
    return size;
}

static I compute(I handle, const char *algorithm, Bytes *message, Bytes *signature) {
    I result = signature ? i_false : 0;
    if (!algorithm || strlen(algorithm) != 5 || algorithm[1] != 'S') return result;
    const char *suffix = algorithm + 2;
    const EVP_MD *digest = !strcmp(suffix, "256")   ? EVP_sha256()
                           : !strcmp(suffix, "384") ? EVP_sha384()
                           : !strcmp(suffix, "512") ? EVP_sha512()
                                                    : NULL;
    if (!digest) return result;
    const char *name = EVP_MD_get0_name(digest);
    if (*algorithm == 'H') {
        if (!i_is(handle, I_BYTES)) return result;
        Bytes *secret = (Bytes *) handle;
        unsigned char mac[EVP_MAX_MD_SIZE];
        size_t n;
        if (!EVP_Q_mac(NULL, "HMAC", NULL, name, NULL, secret->bytes, secret->length, message->bytes, message->length,
                       mac, sizeof mac, &n))
            return result;
        if (signature) return i_bool((size_t) signature->length == n && !CRYPTO_memcmp(mac, signature->bytes, n));
        Bytes *out = (Bytes *) i_bytes((int64_t) n);
        memcpy(out->bytes, mac, n);
        return (I) out;
    }
    if (!i_is(handle, I_HOST) || ((Host *) handle)->close != release_key) return result;
    EVP_PKEY *key = ((Host *) handle)->pointer;
    int width = 0;
    if (*algorithm == 'E') {
        const char *supported = curve(key);
        if (!supported || strcmp(algorithm, supported)) return result;
        width = (EVP_PKEY_get_bits(key) + 7) / 8;
    } else if ((*algorithm != 'P' && *algorithm != 'R') || !EVP_PKEY_is_a(key, "RSA"))
        return result;
    EVP_MD_CTX *md = EVP_MD_CTX_new();
    EVP_PKEY_CTX *pkey = NULL;
    if (!md) return result;
    int ok = signature ? EVP_DigestVerifyInit(md, &pkey, digest, NULL, key)
                       : EVP_DigestSignInit(md, &pkey, digest, NULL, key);
    if (ok <= 0) goto done;
    if (*algorithm == 'P' && (EVP_PKEY_CTX_set_rsa_padding(pkey, RSA_PKCS1_PSS_PADDING) <= 0 ||
                              EVP_PKEY_CTX_set_rsa_pss_saltlen(pkey, RSA_PSS_SALTLEN_DIGEST) <= 0 ||
                              EVP_PKEY_CTX_set_rsa_mgf1_md(pkey, digest) <= 0))
        goto done;
    if (signature) {
        unsigned char buffer[160];
        int n = width ? der_form(signature, width, buffer) : 0;
        if (width && n <= 0) goto done;
        result = i_bool(EVP_DigestVerify(md, width ? buffer : signature->bytes, width ? n : signature->length,
                                         message->bytes, message->length) == 1);
    } else {
        size_t n;
        if (EVP_DigestSign(md, NULL, &n, message->bytes, message->length) <= 0) goto done;
        Bytes *out = (Bytes *) i_bytes((int64_t) n);
        if (EVP_DigestSign(md, out->bytes, &n, message->bytes, message->length) > 0) {
            out->length = (int64_t) n;
            result = width ? jose_form(out, width) : i_keep((I) out);
        }
        i_drop((I) out);
    }
done:
    EVP_MD_CTX_free(md);
    return result;
}

static I apply(I handle, I algorithm, I message, I signature) {
    char *name = i_c_string(algorithm);
    I result = compute(handle, name, (Bytes *) message, (Bytes *) signature);
    ERR_clear_error();
    free(name);
    i_drop(handle);
    i_drop(message);
    if (signature) i_drop(signature);
    return result ? result : i_panic("jose.sign: cannot sign with this key.");
}

I jose_signature(I handle, I algorithm, I message, Services *services) { return apply(handle, algorithm, message, 0); }

I jose_accepts(I handle, I algorithm, I message, I signature, Services *services) {
    return apply(handle, algorithm, message, signature);
}
