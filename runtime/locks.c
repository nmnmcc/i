// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.

// What processors share has a lock, and no lock guards everything. A processor is calm while it does not touch any i value:
// when it waits for a lock, for work, or for a C function. Then another one can look at all values.
#include "tasks.h"
#include <errno.h>
#include <sched.h>
#include <stdlib.h>

#if defined(__x86_64__)
#define PAUSE() __asm__ volatile("pause")
#elif defined(__aarch64__)
#define PAUSE() __asm__ volatile("isb")
#else
#define PAUSE() __asm__ volatile("")
#endif
enum { SPINS = 256 };

Lock i_common;
bool i_several;
int i_started = 1;
static bool stopping; // whether a processor wants the others to be calm
static pthread_mutex_t stop = PTHREAD_MUTEX_INITIALIZER;

// ---- Calm processors ----

void i_be_calm(void) { __atomic_store_n(&i_here()->processor->active, false, __ATOMIC_SEQ_CST); }

void i_be_active(void) {
    Processor *p = i_here()->processor;
    for (;;) {
        __atomic_store_n(&p->active, true, __ATOMIC_SEQ_CST);
        if (!__atomic_load_n(&stopping, __ATOMIC_SEQ_CST)) return;
        __atomic_store_n(&p->active, false, __ATOMIC_SEQ_CST);
        pthread_mutex_lock(&stop);
        pthread_mutex_unlock(&stop);
    }
}

void i_make_way(void) {
    if (!__atomic_load_n(&stopping, __ATOMIC_SEQ_CST)) return;
    i_be_calm();
    i_be_active();
}

// Every processor that runs i code comes to 'i_answer' soon.
void i_ask_all(void) {
    for (int i = 0; i < __atomic_load_n(&i_started, __ATOMIC_SEQ_CST); i++)
        if (!I_LOAD(i_processors[i].asked)) __atomic_store_n(&i_processors[i].asked, 1, __ATOMIC_SEQ_CST);
}

void i_stop(void) {
    Processor *p = i_here()->processor;
    i_be_calm();
    pthread_mutex_lock(&stop);
    __atomic_store_n(&stopping, true, __ATOMIC_SEQ_CST);
    // Only an active processor starts another one, which comes after all others.
    for (int i = 0; i < __atomic_load_n(&i_started, __ATOMIC_SEQ_CST); i++)
        while (__atomic_load_n(&i_processors[i].active, __ATOMIC_SEQ_CST)) {
            __atomic_store_n(&i_processors[i].asked, 1, __ATOMIC_SEQ_CST);
            sched_yield();
        }
    __atomic_store_n(&p->active, true, __ATOMIC_SEQ_CST);
}

void i_go_on(void) {
    __atomic_store_n(&stopping, false, __ATOMIC_SEQ_CST);
    pthread_mutex_unlock(&stop);
}

// ---- Locks ----

// A lock is an integer: free, taken, or taken while threads wait for it. Most of what needs a lock takes less time than the
// system needs to let a thread wait, so a thread tries again for a while before it does.
static bool attempt(Lock *lock) {
    for (int i = 1; i <= SPINS; i *= 2) {
        if (I_LOAD(lock->state) == I_FREE && i_try(lock)) return true;
        for (int k = 0; k < i; k++) PAUSE();
    }
    return false;
}

// Threads that wait for different locks can share a place, because that is rare.
enum { PLACES = 64 };

static struct {
    pthread_mutex_t mutex;
    pthread_cond_t call;
} places[PLACES] = {[0 ... PLACES - 1] = {PTHREAD_MUTEX_INITIALIZER, PTHREAD_COND_INITIALIZER}};

static int place_of(Lock *lock) { return (int) (((uintptr_t) lock * UINT64_C(0x9E3779B97F4A7C15)) >> 58); }

static void wait_for(Lock *lock) {
    int place = place_of(lock);
    pthread_mutex_lock(&places[place].mutex);
    while (__atomic_exchange_n(&lock->state, I_AWAITED, __ATOMIC_ACQUIRE) != I_FREE)
        pthread_cond_wait(&places[place].call, &places[place].mutex);
    pthread_mutex_unlock(&places[place].mutex);
}

// The lock can be gone by now, so only its address is of use.
void i_call_waiting(Lock *lock) {
    int place = place_of(lock);
    pthread_mutex_lock(&places[place].mutex);
    pthread_cond_broadcast(&places[place].call);
    pthread_mutex_unlock(&places[place].mutex);
}

void i_seize_slowly(Lock *lock) {
    if (!attempt(lock)) wait_for(lock);
}

// What has the lock can take long, or wait for a processor that wants the others to be calm.
__attribute__((noinline, cold)) static void seize_later(Lock *lock) {
    if (attempt(lock)) return;
    i_be_calm();
    __atomic_fetch_add(&lock->queued, 1, __ATOMIC_RELAXED);
    wait_for(lock);
    __atomic_fetch_sub(&lock->queued, 1, __ATOMIC_RELAXED);
    I_STORE(lock->turns, lock->turns + 1);
    i_be_active();
}

static void seize_calmly(Lock *lock) {
    if (i_several && !i_try(lock)) seize_later(lock);
}

static bool has(Processor *p, Lock *lock) {
    for (int i = 0; i < p->locks; i++)
        if (p->held[i].lock == lock) return true;
    return false;
}

void i_hold(Lock *lock) {
    Processor *p = i_here()->processor;
    if (p->locks && p->held[p->locks - 1].lock == lock) {
        p->held[p->locks - 1].times++;
        return;
    }
    if (p->locks == I_LOCKS) abort();
    if (!has(p, lock)) seize_calmly(lock);
    p->held[p->locks++] = (Held) {lock, 1};
}

void i_let(void) {
    Processor *p = i_here()->processor;
    Held *last = &p->held[p->locks - 1];
    if (--last->times) return;
    Lock *lock = last->lock;
    p->locks--;
    if (!has(p, lock)) i_free(lock);
}

Held i_take_down(Processor *p) {
    if (!p->locks) return (Held) {0};
    if (p->locks > 1) abort(); // a wait under two locks would keep one of them
    p->locks = 0;
    return p->held[0];
}

Held i_let_go(void) {
    Held held = i_take_down(i_here()->processor);
    if (held.lock) i_free(held.lock);
    return held;
}

void i_take_back(Held held) {
    if (!held.lock) return;
    seize_calmly(held.lock);
    Processor *p = i_here()->processor;
    p->held[0] = held;
    p->locks = 1;
}

void i_give_way(void) {
    Processor *p = i_here()->processor;
    if (!p->locks) return;
    Lock *lock = p->held[p->locks - 1].lock;
    if (!I_LOAD(lock->queued)) return;
    unsigned before = I_LOAD(lock->turns);
    Held held = i_let_go();
    while (I_LOAD(lock->queued) && I_LOAD(lock->turns) == before) sched_yield();
    i_take_back(held);
}
