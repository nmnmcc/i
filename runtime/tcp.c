// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tcp.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>
#include <unistd.h>

bool i_nonblocking(int fd) {
    int flags = fcntl(fd, F_GETFL);
    return flags >= 0 && !fcntl(fd, F_SETFL, flags | O_NONBLOCK) && !fcntl(fd, F_SETFD, FD_CLOEXEC);
}

bool i_ready(int fd, short events, int ms) {
    struct pollfd p = {fd, events, 0};
    if (!i_poll(&p, 1, ms)) {
        errno = EINTR;
        return false;
    }
    if (!p.revents) {
        errno = ETIMEDOUT;
        return false;
    }
    return true;
}

static bool numeric(const char *host) {
    struct in6_addr address;
    return inet_pton(AF_INET, host, &address) || inet_pton(AF_INET6, host, &address);
}

static struct addrinfo *addresses(const char *host, int port, bool literal) {
    char service[16];
    snprintf(service, sizeof service, "%d", port);
    struct addrinfo hint = {.ai_socktype = SOCK_STREAM, .ai_flags = AI_NUMERICSERV};
    if (literal) hint.ai_flags |= AI_NUMERICHOST;
    struct addrinfo *list = NULL;
    return getaddrinfo(host, service, &hint, &list) ? NULL : list;
}

static int open_socket(struct addrinfo *a) {
    int fd = socket(a->ai_family, SOCK_STREAM, IPPROTO_TCP);
    if (fd >= 0 && !i_nonblocking(fd)) {
        close(fd);
        return -1;
    }
    return fd;
}

int i_listen(const char *host, int *port) {
    if (!strcmp(host, "localhost")) host = "127.0.0.1";
    if (!numeric(host)) {
        errno = EINVAL;
        return -1;
    }
    if (*port < 0 || *port > 65535) {
        errno = EADDRNOTAVAIL;
        return -1;
    }
    struct addrinfo *a = addresses(host, *port, true);
    if (!a) {
        errno = EADDRNOTAVAIL;
        return -1;
    }
    int fd = open_socket(a);
    if (fd >= 0) {
        int one = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
        struct sockaddr_storage sa;
        socklen_t len = sizeof sa;
        if (bind(fd, a->ai_addr, a->ai_addrlen) || listen(fd, SOMAXCONN) ||
            getsockname(fd, (struct sockaddr *) &sa, &len)) {
            int error = errno;
            close(fd);
            errno = error;
            fd = -1;
        } else if (sa.ss_family == AF_INET6)
            *port = ntohs(((struct sockaddr_in6 *) &sa)->sin6_port);
        else
            *port = ntohs(((struct sockaddr_in *) &sa)->sin_port);
    }
    freeaddrinfo(a);
    return fd;
}

// The system resolver can block. Its worker owns only plain C data and closes
// a pipe when done. A cancelled lookup can release its side without waiting.
typedef struct {
    atomic_int references;
    int done, port;
    struct addrinfo *result;
    atomic_bool ready;
    char host[];
} Lookup;

static void release(Lookup *q) {
    if (atomic_fetch_sub(&q->references, 1) != 1) return;
    if (q->result) freeaddrinfo(q->result);
    free(q);
}

static void *resolve(void *data) {
    Lookup *q = data;
    q->result = addresses(q->host, q->port, false);
    atomic_store(&q->ready, true);
    close(q->done);
    release(q);
    return NULL;
}

static struct addrinfo *lookup(const char *host, int port, int ms) {
    if (numeric(host)) return addresses(host, port, true);
    int pair[2];
    if (pipe(pair)) return NULL;
    fcntl(pair[0], F_SETFD, FD_CLOEXEC);
    fcntl(pair[1], F_SETFD, FD_CLOEXEC);
    Lookup *q = calloc(1, sizeof *q + strlen(host) + 1);
    if (!q) abort();
    atomic_init(&q->references, 2);
    atomic_init(&q->ready, false);
    q->port = port;
    q->done = pair[1];
    strcpy(q->host, host);
    pthread_t worker;
    int error = pthread_create(&worker, NULL, resolve, q);
    struct addrinfo *result = NULL;
    if (error) {
        close(pair[1]);
        release(q);
        errno = error;
    } else {
        pthread_detach(worker);
        if (i_ready(pair[0], POLLIN, ms) && atomic_load(&q->ready)) {
            result = q->result;
            q->result = NULL;
            if (!result) errno = EHOSTUNREACH;
        }
    }
    close(pair[0]);
    release(q);
    return result;
}

int i_connect(const char *host, int port, int ms) {
    struct addrinfo *list = lookup(host, port, ms);
    if (!list) return -1;
    int fd = -1, error = ECONNREFUSED;
    for (struct addrinfo *a = list; a && !i_leaving.why; a = a->ai_next) {
        fd = open_socket(a);
        if (fd < 0) {
            error = errno;
            continue;
        }
        if (!connect(fd, a->ai_addr, a->ai_addrlen)) break;
        if (errno == EINPROGRESS && i_ready(fd, POLLOUT, ms)) {
            socklen_t n = sizeof error;
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &n)) error = errno;
            if (!error) break;
        } else
            error = errno;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(list);
    errno = error;
    return fd;
}

void i_tcp_init(Tcp *tcp, int fd) {
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    *tcp = (Tcp) {.fd = fd, .read_event = POLLIN, .write_event = POLLOUT};
}
