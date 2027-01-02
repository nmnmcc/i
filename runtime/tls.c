// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tcp.h"
#include <arpa/inet.h>
#include <errno.h>
#include <openssl/ssl.h>
#include <openssl/err.h>
#include <openssl/x509v3.h>
#include <string.h>
#include <unistd.h>

static const unsigned char protocols[] = "\x02h2\x08http/1.1";

static int select_protocol(SSL *ssl, const unsigned char **out, unsigned char *size, const unsigned char *in,
                           unsigned int length, void *data) {
    unsigned char *chosen;
    if (SSL_select_next_proto(&chosen, size, protocols, sizeof protocols - 1, in, length) != OPENSSL_NPN_NEGOTIATED)
        return SSL_TLSEXT_ERR_NOACK;
    *out = chosen;
    return SSL_TLSEXT_ERR_OK;
}

static SSL_CTX *context(const SSL_METHOD *method) {
    ERR_clear_error();
    SSL_CTX *ctx = SSL_CTX_new(method);
    if (ctx && !SSL_CTX_set_min_proto_version(ctx, TLS1_2_VERSION)) {
        SSL_CTX_free(ctx);
        return NULL;
    }
    return ctx;
}

SSL_CTX *i_tls_server(const char *certificate, const char *key, bool *usable) {
    *usable = false;
    SSL_CTX *ctx = context(TLS_server_method());
    if (!ctx) return NULL;
    SSL_CTX_set_alpn_select_cb(ctx, select_protocol, NULL);
    BIO *pem = BIO_new_mem_buf(certificate, -1);
    X509 *leaf = pem ? PEM_read_bio_X509_AUX(pem, NULL, NULL, NULL) : NULL;
    bool ok = leaf && SSL_CTX_use_certificate(ctx, leaf) == 1;
    if (ok) *usable = X509_check_purpose(leaf, X509_PURPOSE_SSL_SERVER, 0) == 1;
    X509_free(leaf);
    while (ok) {
        X509 *issuer = PEM_read_bio_X509(pem, NULL, NULL, NULL);
        if (!issuer) {
            ERR_clear_error();
            break;
        }
        ok = SSL_CTX_add1_chain_cert(ctx, issuer) == 1;
        X509_free(issuer);
    }
    BIO_free(pem);
    if (ok) {
        pem = BIO_new_mem_buf(key, -1);
        EVP_PKEY *secret = pem ? PEM_read_bio_PrivateKey(pem, NULL, NULL, (void *) "") : NULL;
        ok = secret && SSL_CTX_use_PrivateKey(ctx, secret) == 1 && SSL_CTX_check_private_key(ctx) == 1;
        EVP_PKEY_free(secret);
        BIO_free(pem);
    }
    if (ok) return ctx;
    SSL_CTX_free(ctx);
    return NULL;
}

SSL_CTX *i_tls_client(const char *authority) {
    SSL_CTX *ctx = context(TLS_client_method());
    if (!ctx) return NULL;
    SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER, NULL);
    if (!*authority) {
        if (SSL_CTX_set_default_verify_paths(ctx)) return ctx;
    } else {
        BIO *pem = BIO_new_mem_buf(authority, -1);
        X509_STORE *store = SSL_CTX_get_cert_store(ctx);
        bool loaded = false;
        while (pem) {
            X509 *cert = PEM_read_bio_X509_AUX(pem, NULL, NULL, NULL);
            if (!cert) break;
            if (X509_STORE_add_cert(store, cert)) loaded = true;
            X509_free(cert);
        }
        BIO_free(pem);
        ERR_clear_error();
        if (loaded) return ctx;
    }
    SSL_CTX_free(ctx);
    return NULL;
}

void i_tls_close(SSL_CTX *ctx) { SSL_CTX_free(ctx); }

const char *i_tls_error(void) {
    const char *why = ERR_reason_error_string(ERR_peek_last_error());
    return why ? why : "TLS handshake failed.";
}

// This call must immediately follow the SSL operation, before yielding.
static ssize_t again(SSL *ssl, int result, short *event) {
    switch (SSL_get_error(ssl, result)) {
    case SSL_ERROR_ZERO_RETURN:
        return 0;
    case SSL_ERROR_WANT_READ:
        *event = POLLIN;
        errno = EAGAIN;
        break;
    case SSL_ERROR_WANT_WRITE:
        *event = POLLOUT;
        errno = EAGAIN;
        break;
    default:
        errno = EPROTO;
        break;
    }
    return -1;
}

bool i_tls_start(Tcp *tcp, SSL_CTX *ctx, const char *host, bool offer_h2) {
    SSL *ssl = tcp->tls = SSL_new(ctx);
    if (!ssl) return false;
    // TCP owns the descriptor and resolves the address. Using a descriptor
    // BIO keeps OpenSSL's second copy of the resolver out of static links.
    BIO *stream = BIO_new_fd(tcp->fd, BIO_NOCLOSE);
    if (!stream) return false;
    SSL_set_bio(ssl, stream, stream);
    SSL_set_mode(ssl, SSL_MODE_ENABLE_PARTIAL_WRITE | SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER);
    if (host) {
        SSL_set_connect_state(ssl);
        struct in6_addr ip;
        if (inet_pton(AF_INET, host, &ip) || inet_pton(AF_INET6, host, &ip)) {
            if (!X509_VERIFY_PARAM_set1_ip_asc(SSL_get0_param(ssl), host)) return false;
        } else if (!SSL_set_tlsext_host_name(ssl, host) || !SSL_set1_host(ssl, host))
            return false;
        if (offer_h2 && SSL_set_alpn_protos(ssl, protocols, sizeof protocols - 1)) return false;
    } else
        SSL_set_accept_state(ssl);
    for (;;) {
        ERR_clear_error();
        int result = SSL_do_handshake(ssl);
        if (result == 1) break;
        short event = 0;
        if (!again(ssl, result, &event) || !event || !i_ready(tcp->fd, event, 100000)) return false;
    }
    const unsigned char *name;
    unsigned len;
    SSL_get0_alpn_selected(ssl, &name, &len);
    tcp->h2 = len == 2 && !memcmp(name, "h2", 2);
    return true;
}

void i_tcp_close(Tcp *tcp) {
    if (tcp->tls) {
        SSL_shutdown(tcp->tls);
        SSL_free(tcp->tls);
        tcp->tls = NULL;
    }
    i_end_watch(tcp->fd);
    close(tcp->fd);
    tcp->fd = -1;
}

ssize_t i_tcp_read(Tcp *tcp, void *bytes, size_t n) {
    tcp->read_event = POLLIN;
    if (!tcp->tls) return recv(tcp->fd, bytes, n, 0);
    ERR_clear_error();
    int result = SSL_read(tcp->tls, bytes, n > INT_MAX ? INT_MAX : (int) n);
    return result > 0 ? result : again(tcp->tls, result, &tcp->read_event);
}

ssize_t i_tcp_write(Tcp *tcp, void *bytes, size_t n) {
    tcp->write_event = POLLOUT;
    if (!tcp->tls) return send(tcp->fd, bytes, n, 0);
    ERR_clear_error();
    int result = SSL_write(tcp->tls, bytes, n > INT_MAX ? INT_MAX : (int) n);
    return result > 0 ? result : again(tcp->tls, result, &tcp->write_event);
}
