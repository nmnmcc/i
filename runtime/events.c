// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "events.h"
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>

static int list = -1;

void i_events_close(void) {
    if (list >= 0) close(list);
    list = -1;
}

int i_own_descriptor(int fd) {
    if (fd < 0) return -1;
    int own = fd < 3 ? fcntl(fd, F_DUPFD_CLOEXEC, 3) : fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 ? -1 : fd;
    if (own != fd) {
        int error = errno;
        close(fd);
        errno = error;
    }
    return own;
}

#ifdef __linux__
#include <sys/epoll.h>

// The events have the same numbers as those of 'poll'.
_Static_assert(EPOLLIN == POLLIN && EPOLLOUT == POLLOUT && EPOLLERR == POLLERR && EPOLLHUP == POLLHUP,
               "epoll must name events as poll does.");

static bool watch(int fd, uint32_t events, uint32_t serial) {
    if (list < 0 && (list = i_own_descriptor(epoll_create1(EPOLL_CLOEXEC))) < 0) return false;
    struct epoll_event event = {.events = events, .data.u64 = (uint64_t) serial << 32 | (uint32_t) fd};
    // The system forgets a descriptor when it is closed.
    return !epoll_ctl(list, EPOLL_CTL_MOD, fd, &event) ||
           (errno == ENOENT && !epoll_ctl(list, EPOLL_CTL_ADD, fd, &event));
}

bool i_events_watch(int fd, short events, uint32_t serial) {
    return watch(fd, (uint32_t) events | EPOLLONESHOT, serial);
}

bool i_events_keep(int fd, uint32_t serial) { return watch(fd, EPOLLIN | EPOLLOUT | EPOLLRDHUP | EPOLLET, serial); }

static short ended(uint32_t events) {
    if (events & (EPOLLERR | EPOLLHUP)) return (short) (POLLIN | POLLOUT | (events & (EPOLLERR | EPOLLHUP)));
    return events & EPOLLRDHUP ? POLLIN : 0;
}

int i_events_wait(Event *found, int room, int timeout) {
    if (list < 0) return poll(NULL, 0, timeout);
    struct epoll_event events[room];
    int count = epoll_wait(list, events, room, timeout);
    for (int i = 0; i < count; i++)
        found[i] = (Event) {.fd = (int) (uint32_t) events[i].data.u64,
                            .serial = (uint32_t) (events[i].data.u64 >> 32),
                            .events = (short) (events[i].events & (POLLIN | POLLOUT | POLLERR | POLLHUP)),
                            .ended = ended(events[i].events)};
    return count;
}

#else
#include <sys/event.h>
#include <sys/time.h>

static bool watch(int fd, short events, unsigned short how, uint32_t serial) {
    if (list < 0 && (list = i_own_descriptor(kqueue())) < 0) return false;
    struct kevent changes[2];
    int count = 0;
    void *mark = (void *) (uintptr_t) serial;
    if (events & POLLIN) EV_SET(&changes[count++], fd, EVFILT_READ, EV_ADD | EV_ENABLE | how, 0, 0, mark);
    if (events & POLLOUT) EV_SET(&changes[count++], fd, EVFILT_WRITE, EV_ADD | EV_ENABLE | how, 0, 0, mark);
    return count && !kevent(list, changes, count, NULL, 0, NULL);
}

bool i_events_watch(int fd, short events, uint32_t serial) { return watch(fd, events, EV_ONESHOT, serial); }

bool i_events_keep(int fd, uint32_t serial) { return watch(fd, POLLIN | POLLOUT, EV_CLEAR, serial); }

int i_events_wait(Event *found, int room, int timeout) {
    if (list < 0) return poll(NULL, 0, timeout);
    struct kevent events[room];
    struct timespec time = {timeout / 1000, timeout % 1000 * 1000000L};
    int count = kevent(list, NULL, 0, events, room, timeout < 0 ? NULL : &time);
    for (int i = 0; i < count; i++) {
        short event = events[i].filter == EVFILT_READ ? POLLIN : POLLOUT;
        bool ended = events[i].flags & EV_EOF;
        found[i] = (Event) {.fd = (int) events[i].ident,
                            .serial = (uint32_t) (uintptr_t) events[i].udata,
                            .events = (short) (event | (ended ? POLLHUP : 0)),
                            .ended = ended ? event : 0};
    }
    return count;
}
#endif
