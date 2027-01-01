// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <mpdecimal.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>

enum { max_digits = 200000 };

static mpd_context_t context(int mode) {
    const int rounding[] = {MPD_ROUND_HALF_UP, MPD_ROUND_HALF_EVEN, MPD_ROUND_DOWN, MPD_ROUND_FLOOR, MPD_ROUND_CEILING};
    mpd_context_t c;
    mpd_maxcontext(&c);
    c.round = rounding[mode];
    return c;
}

static mpd_t *decimal(void) {
    mpd_t *v = mpd_qnew();
    if (!v) abort();
    return v;
}

// The same three keys serve equality, ordering and hashing. For negative numbers
// the digits and the order of the powers are reversed. ':' sorts after every digit.
static I encode(mpd_t *value, uint32_t status) {
    mpd_context_t c = context(0);
    mpd_qreduce(value, value, &c, &status);
    if (status & MPD_Errors || !mpd_isfinite(value)) {
        mpd_del(value);
        return i_panic("Decimal arithmetic failed.");
    }
    int sign = mpd_iszero(value) ? 0 : mpd_isnegative(value) ? -1 : 1;
    int64_t first = sign * (value->exp + value->digits);
    I digits;
    if (!sign)
        digits = i_string(0);
    else {
        value->exp = 0;
        mpd_set_positive(value);
        char *text = mpd_to_sci(value, 0);
        if (!text) {
            mpd_del(value);
            return i_panic("Out of memory.");
        }
        size_t n = strlen(text);
        digits = i_string(n + (sign < 0));
        uint16_t *units = ((String *) digits)->units;
        for (size_t i = 0; i < n; i++) units[i] = sign < 0 ? '9' - text[i] + '0' : text[i];
        if (sign < 0) units[n] = ':';
        mpd_free(text);
    }
    mpd_del(value);
    I result = i_set(i_shape(0, "", 3, 0, NULL));
    I_FIELD(result, 0) = i_int(sign);
    I_FIELD(result, 1) = i_int(first);
    I_FIELD(result, 2) = digits;
    return result;
}

static mpd_t *decode(I parts, uint32_t *status) {
    int64_t sign = i_to_int(I_FIELD(parts, 0)), first = i_to_int(I_FIELD(parts, 1));
    String *digits = (String *) I_FIELD(parts, 2);
    mpd_t *value = decimal();
    if (!sign)
        mpd_qset_i64_exact(value, 0, status);
    else {
        size_t n = (size_t) digits->length - (sign < 0);
        char *text = malloc(n + 2);
        if (!text) abort();
        if (sign < 0) text[0] = '-';
        for (size_t i = 0; i < n; i++)
            text[i + (sign < 0)] = (char) (sign < 0 ? '9' - digits->units[i] + '0' : digits->units[i]);
        text[n + (sign < 0)] = 0;
        mpd_qset_string_exact(value, text, status);
        value->exp = sign * first - (mpd_ssize_t) n;
        free(text);
    }
    i_drop(parts);
    return value;
}

I i_p_decimal_parse(I input, Services *services) {
    char *text = i_c_string(input);
    if (!text) return i_optional(0);
    const char *p = text + (*text == '-' || *text == '+');
    size_t digits = strspn(p, "0123456789");
    p += digits;
    if (*p == '.') {
        size_t fraction = strspn(++p, "0123456789");
        digits += fraction;
        p += fraction;
    }
    bool valid = digits && digits <= max_digits;
    if (*p == 'e' || *p == 'E') {
        p++;
        char *end;
        errno = 0;
        long exponent = strtol(p, &end, 10);
        valid = valid && !errno && p != end && (*p == '-' || *p == '+' || (*p >= '0' && *p <= '9')) &&
                exponent >= -max_digits && exponent <= max_digits;
        p = end;
    }
    I result = 0;
    if (valid && !*p) {
        uint32_t status = 0;
        mpd_t *v = decimal();
        mpd_qset_string_exact(v, text, &status);
        result = encode(v, status);
    }
    free(text);
    return i_optional(result);
}

I i_p_decimal_int(I parts, Services *services) {
    uint32_t status = 0;
    mpd_t *v = decode(parts, &status);
    int64_t value = mpd_qget_i64(v, &status);
    mpd_del(v);
    return i_optional(status ? 0 : i_int(value));
}

I i_p_decimal_float(I parts, Services *services) {
    uint32_t status = 0;
    mpd_t *v = decode(parts, &status);
    char *text = mpd_to_sci(v, 0);
    mpd_del(v);
    if (!text) return i_panic("Out of memory.");
    double n = strtod(text, NULL);
    mpd_free(text);
    return i_float(n);
}

static I formatted(mpd_t *v, uint32_t status) {
    mpd_context_t c = context(0);
    if (mpd_iszero(v)) mpd_set_positive(v);
    char *text = mpd_qformat(v, "f", &c, &status);
    mpd_del(v);
    if (!text) return i_panic("Decimal formatting failed.");
    I result = i_text(text);
    mpd_free(text);
    return result;
}

I i_p_decimal_text(I parts, Services *services) {
    uint32_t status = 0;
    mpd_t *v = decode(parts, &status);
    return formatted(v, status);
}

typedef void (*Operation)(mpd_t *, const mpd_t *, const mpd_t *, const mpd_context_t *, uint32_t *);

static I binary(I left, I right, Operation op) {
    uint32_t status = 0;
    mpd_context_t c = context(0);
    mpd_t *x = decode(left, &status), *y = decode(right, &status);
    op(x, x, y, &c, &status);
    mpd_del(y);
    return encode(x, status);
}

I i_p_decimal_add(I a, I b, Services *s) { return binary(a, b, mpd_qadd); }

I i_p_decimal_subtract(I a, I b, Services *s) { return binary(a, b, mpd_qsub); }

I i_p_decimal_multiply(I a, I b, Services *s) { return binary(a, b, mpd_qmul); }

static I rounded(I parts, I divisor, I count, I mode, bool format) {
    int64_t places = i_to_int(count);
    mpd_context_t c = context((int) i_to_int(mode));
    i_drop(count);
    i_drop(mode);
    if (places < -max_digits || places > max_digits) {
        i_drop(parts);
        if (divisor) i_drop(divisor);
        return i_panic("decimals.%s: there are too many places.", divisor ? "divide" : format ? "format" : "round");
    }
    uint32_t status = 0;
    mpd_t *x = decode(parts, &status);
    if (divisor) {
        mpd_t *y = decode(divisor, &status);
        if (mpd_iszero(y)) {
            mpd_del(x);
            mpd_del(y);
            return i_panic("decimals.divide: division by zero.");
        }
        // Keep enough digits to distinguish a tie from its nearest neighbour,
        // even when the divisor is large. Only rescale rounds to the requested place.
        mpd_ssize_t digits = mpd_adjexp(x) - mpd_adjexp(y) + places + 1;
        c.prec = (digits > 0 ? digits : 0) + y->digits + 2;
        mpd_qdiv(x, x, y, &c, &status);
        mpd_del(y);
    }
    if (format || x->exp < -places) mpd_qrescale(x, x, -places, &c, &status);
    return format ? formatted(x, status) : encode(x, status);
}

I i_p_decimal_format(I a, I n, I mode, Services *s) { return rounded(a, 0, n, mode, true); }

I i_p_decimal_round(I a, I n, I mode, Services *s) { return rounded(a, 0, n, mode, false); }

I i_p_decimal_divide(I a, I b, I n, I mode, Services *s) { return rounded(a, b, n, mode, false); }
