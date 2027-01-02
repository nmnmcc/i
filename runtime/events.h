// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#ifndef I_EVENTS_H
#define I_EVENTS_H
#include <poll.h>
#include <stdbool.h>
#include <stdint.h>

// What the system says about descriptors. It keeps the list of those that are watched, so the time that a wait takes does not
// depend on how many there are.
typedef struct {
    int fd;
    uint32_t serial;
    short events; // those of 'poll'
    short ended;  // those that hold from now on, because the connection has ended
} Event;

// Reports the next time that one of the events holds, with this serial number, and then no more. It replaces what was
// watched on the descriptor before. False if the system cannot watch it, such as a file.
bool i_events_watch(int fd, short events, uint32_t serial);

// Reports each time that one can read or write again, with this serial number, until the descriptor is closed.
bool i_events_keep(int fd, uint32_t serial);

// Waits for so many milliseconds, or without an end if it is less than 0, and returns the number of events. Other threads
// can watch further descriptors meanwhile.
int i_events_wait(Event *found, int room, int timeout);

void i_events_close(void);

// Gives a new descriptor of the runtime a number that is not that of a closed standard stream, and keeps it from the
// programs that a command starts. Closes it and returns -1 if the system has no number left.
int i_own_descriptor(int fd);
#endif
