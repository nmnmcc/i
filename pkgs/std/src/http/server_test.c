// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tcp.h"
#include <errno.h>
#include <openssl/pem.h>
#include <openssl/x509v3.h>
#include <string.h>
#include <unistd.h>

// Make requests without the client so the server has to handle arbitrary
// request targets and peers that stop halfway through the HTTP/2 preface.
static void hang_up(void *raw) { close((int) (intptr_t) raw); }

I server_test_linger(I address, I message, Services *s) {
    char *text = i_c_string(address);
    const char *colon = strrchr(text, ':');
    int fd = colon ? i_connect("127.0.0.1", atoi(colon + 1), 5000) : -1;
    free(text);
    Bytes *b = (Bytes *) i_p_utf8_encode(message, NULL);
    for (size_t at = 0; fd >= 0 && at < (size_t) b->length;) {
        ssize_t n = send(fd, b->bytes + at, (size_t) b->length - at, 0);
        if (n > 0)
            at += (size_t) n;
        else if (errno != EAGAIN || !i_ready(fd, POLLOUT, 5000)) {
            close(fd);
            fd = -1;
        }
    }
    i_drop((I) b);
    if (fd < 0) return i_leaving.why ? 0 : i_panic("Cannot send the test request.");
    return i_host((void *) (intptr_t) fd, hang_up);
}

I server_test_exchange(I address, I message, Services *s) {
    I ref = server_test_linger(address, message, s);
    if (!ref) return 0;
    int fd = (int) (intptr_t) ((Host *) ref)->pointer;
    char answer[8192];
    size_t size = 0;
    while (size < sizeof answer) {
        ssize_t n = recv(fd, answer + size, sizeof answer - size, 0);
        if (n > 0)
            size += (size_t) n;
        else if (!n || errno != EAGAIN || !i_ready(fd, POLLIN, 5000))
            break;
    }
    i_drop(ref);
    return i_leaving.why ? 0 : i_decode((uint8_t *) answer, size);
}

static bool add(X509 *cert, int kind, const char *text) {
    X509_EXTENSION *extension = X509V3_EXT_conf_nid(NULL, NULL, kind, text);
    if (!extension) return false;
    bool ok = X509_add_ext(cert, extension, -1);
    X509_EXTENSION_free(extension);
    return ok;
}

static I pem(BIO *bio) {
    char *data;
    long n = BIO_get_mem_data(bio, &data);
    return i_decode((uint8_t *) data, (size_t) n);
}

// A new key for every test. The client-only certificate must not work on a server.
I server_test_certificate(I client, Services *s) {
    bool only = i_equal(client, i_true);
    i_drop(client);
    EVP_PKEY *key = EVP_PKEY_Q_keygen(NULL, NULL, "EC", "P-256");
    X509 *cert = X509_new();
    BIO *chain = BIO_new(BIO_s_mem()), *secret = BIO_new(BIO_s_mem());
    I result = 0;
    if (key && cert && chain && secret && X509_set_version(cert, 2) &&
        ASN1_INTEGER_set(X509_get_serialNumber(cert), 1) && X509_gmtime_adj(X509_getm_notBefore(cert), -3600) &&
        X509_gmtime_adj(X509_getm_notAfter(cert), 3600) && X509_set_pubkey(cert, key) &&
        X509_NAME_add_entry_by_txt(X509_get_subject_name(cert), "CN", MBSTRING_ASC, (const unsigned char *) "localhost",
                                   -1, -1, 0) &&
        X509_set_issuer_name(cert, X509_get_subject_name(cert)) &&
        add(cert, NID_subject_alt_name, "IP:127.0.0.1,DNS:localhost") &&
        add(cert, NID_ext_key_usage, only ? "clientAuth" : "serverAuth") && X509_sign(cert, key, EVP_sha256()) &&
        PEM_write_bio_X509(chain, cert) && PEM_write_bio_PrivateKey(secret, key, NULL, NULL, 0, NULL, NULL))
        result = i_pair(pem(chain), pem(secret));
    BIO_free(chain);
    BIO_free(secret);
    X509_free(cert);
    EVP_PKEY_free(key);
    return result ? result : i_panic("Cannot create a test certificate.");
}
