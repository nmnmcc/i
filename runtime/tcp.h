// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_TCP_H
#define I_TCP_H
#include "tasks.h"
#include <stdlib.h>
#include <sys/socket.h>

typedef struct ssl_ctx_st SSL_CTX;

typedef struct {
    int fd;
    struct ssl_st *tls;
    short read_event, write_event;
    bool h2;
} Tcp;

bool i_nonblocking(int fd);
int i_listen(const char *host, int *port);
int i_connect(const char *host, int port, int milliseconds);
void i_tcp_init(Tcp *tcp, int fd);
void i_tcp_close(Tcp *tcp);
ssize_t i_tcp_read(Tcp *tcp, void *bytes, size_t n);
ssize_t i_tcp_write(Tcp *tcp, const void *bytes, size_t n);
bool i_ready(int fd, short events, int ms);
SSL_CTX *i_tls_server(const char *certificate, const char *key, bool *usable);
SSL_CTX *i_tls_client(const char *authority);
void i_tls_close(SSL_CTX *ctx);
bool i_tls_start(Tcp *tcp, SSL_CTX *ctx, const char *host, bool offer_h2);
const char *i_tls_error(void);
#endif
