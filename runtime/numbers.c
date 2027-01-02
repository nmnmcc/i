// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <unistd.h>
#include <sys/random.h>

// SplitMix64 is used only for reproducible, explicitly seeded computations.
I i_p_advance(I state, Services *s) {
    uint64_t x = i_to_int(state);
    i_drop(state);
    return i_int((int64_t) (x + UINT64_C(0x9e3779b97f4a7c15)));
}

I i_p_mix(I state, Services *s) {
    uint64_t x = i_to_int(state);
    i_drop(state);
    x = (x ^ (x >> 30)) * UINT64_C(0xbf58476d1ce4e5b9);
    x = (x ^ (x >> 27)) * UINT64_C(0x94d049bb133111eb);
    return i_int((int64_t) (x ^ (x >> 31)));
}

I i_p_scaled(I bits, I bound, Services *s) {
    uint64_t x = i_to_int(bits), n = i_to_int(bound);
    i_drop(bits);
    i_drop(bound);
    return i_int((int64_t) (n ? (__uint128_t) x * n >> 64 : x));
}

I i_p_distance(I low, I high, Services *s) {
    int64_t a = i_to_int(low), b = i_to_int(high);
    i_drop(low);
    i_drop(high);
    if (a >= b) return i_panic("random.int: there is no integer from %lld up to %lld.", (long long) a, (long long) b);
    return i_int((int64_t) ((uint64_t) b - (uint64_t) a));
}

I i_p_drawn(I bound, Services *s) {
    uint64_t n = i_to_int(bound), x;
    i_drop(bound);
    for (;;) {
        if (getentropy(&x, sizeof x)) return i_panic("Cannot read the system random source.");
        if (!n) return i_int((int64_t) x);
        __uint128_t product = (__uint128_t) x * n;
        if ((uint64_t) product >= -n % n) return i_int((int64_t) (product >> 64));
    }
}

I i_p_shuffled(I items, I below, Services *s) {
    int64_t n = ((Array *) items)->length;
    I result = i_array(n, n);
    for (int64_t i = 0; i < n; i++) I_ITEM(result, i) = i_keep(I_ITEM(items, i));
    i_drop(items);
    for (int64_t i = n - 1; i > 0; i--) {
        I index = i_apply1(i_keep(below), i_int(i + 1), i_keep_services(s));
        if (!index) {
            i_drop(result);
            i_drop(below);
            return 0;
        }
        int64_t j = i_to_int(index);
        i_drop(index);
        if (j < 0 || j > i) {
            i_drop(result);
            i_drop(below);
            return i_panic("random.shuffle: Invalid random index.");
        }
        I value = I_ITEM(result, i);
        I_ITEM(result, i) = I_ITEM(result, j);
        I_ITEM(result, j) = value;
    }
    i_drop(below);
    return result;
}
