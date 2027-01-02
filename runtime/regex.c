// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "native.h"
#include <stdlib.h>
#include <string.h>
#include <regex.h>
#define PCRE2_CODE_UNIT_WIDTH 16
#include <pcre2.h>

// The patterns that a thread has used last, by their hash. To compile one takes far longer than most searches, and a program
// uses the same ones again and again. Nothing here waits, so a task cannot go on in another thread meanwhile.
typedef struct {
    String *pattern; // only its length and its units
    pcre2_code *code;
    pcre2_match_data *data;
} Pattern;

enum { PATTERNS = 64, LONGEST = 1024 };

static void forget(Pattern *p) {
    pcre2_match_data_free(p->data);
    pcre2_code_free(p->code);
    free(p->pattern);
    *p = (Pattern) {0};
}

static I problem_of(String *s, int error) {
    uint16_t message[256];
    int n = pcre2_get_error_message(error, message, 256);
    I text = i_append(i_text("Invalid pattern '"), s->units, s->length);
    text = i_append_ascii(text, "': ");
    return n > 0 ? i_append(text, message, n) : i_append_ascii(text, "Invalid regular expression.");
}

// The result is valid until the next call. The subject is a sequence of UTF-16 code units, and a lone surrogate is valid in i.
static Pattern *compile(I pattern, I *problem) {
    static _Thread_local Pattern patterns[PATTERNS + 1];
    String *s = (String *) pattern;
    size_t size = (size_t) s->length * sizeof *s->units;
    uint32_t hash = 0;
    for (int64_t i = 0; i < s->length; i++) hash = (hash ^ s->units[i]) * UINT32_C(0x9E3779B1);
    // Long patterns share a place, so that they do not fill the memory.
    Pattern *p = &patterns[s->length > LONGEST ? PATTERNS : hash >> 26];
    if (p->pattern && p->pattern->length == s->length && !memcmp(p->pattern->units, s->units, size)) return p;
    forget(p);
    PCRE2_SIZE offset;
    int error;
    p->code = pcre2_compile(s->units, s->length, PCRE2_UCP | PCRE2_ALT_BSUX | PCRE2_DOLLAR_ENDONLY | PCRE2_NEVER_UTF,
                            &error, &offset, NULL);
    if (!p->code) {
        *problem = problem_of(s, error);
        return NULL;
    }
    p->data = pcre2_match_data_create_from_pattern(p->code, NULL);
    p->pattern = malloc(sizeof(String) + size);
    if (!p->data || !p->pattern) abort();
    p->pattern->length = s->length;
    memcpy(p->pattern->units, s->units, size);
    return p;
}

I i_p_regex_problem(I pattern, Services *services) {
    I problem = 0;
    Pattern *p = compile(pattern, &problem);
    if (p) {
        uint32_t refs;
        pcre2_pattern_info(p->code, PCRE2_INFO_BACKREFMAX, &refs);
        String *s = (String *) pattern;
        if (refs) {
            I text = i_append(i_text("Matching the pattern '"), s->units, s->length);
            problem = i_append_ascii(text, "' needs backtracking, which can take forever.");
        }
    }
    i_drop(pattern);
    return problem ? problem : i_text("");
}

static I invalid(I problem) {
    char *text = i_c_string(problem);
    I result = i_panic("%s", text ? text : "Invalid regular expression.");
    free(text);
    return result;
}

static I slice(String *s, size_t *span) {
    if (*span == PCRE2_UNSET) return i_text("");
    return i_append(i_string(0), s->units + span[0], span[1] - span[0]);
}

static I capture(String *s, pcre2_match_data *data) {
    size_t *spans = pcre2_get_ovector_pointer(data);
    int count = pcre2_get_ovector_count(data) - 1;
    I groups = i_array(count, count);
    for (int i = 0; i < count; i++) I_ITEM(groups, i) = slice(s, spans + 2 * (i + 1));
    I result = i_set(i_shape(0, "", 3, 0, NULL));
    I_FIELD(result, 0) = slice(s, spans);
    I_FIELD(result, 1) = i_int(*spans);
    I_FIELD(result, 2) = groups;
    return result;
}

// A search that uses up its backtracking budget can still be proved unsuccessful.
// Use the system automaton only for the common ASCII subset of extended regular
// expressions. Captures and match selection always come from the same PCRE2 pattern.
static bool absent(String *pattern, String *text) {
    for (int64_t i = 0; i < pattern->length; i++) {
        unsigned c = pattern->units[i];
        if (c < 32 || c > 126 || strchr("\\[]{}", c)) return false;
        if (i && strchr("+*?", c) && strchr("(+*?", pattern->units[i - 1])) return false;
    }
    for (int64_t i = 0; i < text->length; i++)
        if (text->units[i] < 32 || text->units[i] > 126) return false;
    char *expression = i_c_string(i_keep((I) pattern));
    char *subject = i_c_string(i_keep((I) text));
    bool result = false;
    regex_t compiled;
    if (expression && subject && !regcomp(&compiled, expression, REG_EXTENDED | REG_NOSUB)) {
        result = regexec(&compiled, subject, 0, NULL, 0) == REG_NOMATCH;
        regfree(&compiled);
    }
    free(expression);
    free(subject);
    return result;
}

static int search(Pattern *p, String *text, size_t at) {
    pcre2_code *code = p->code;
    pcre2_match_data *data = p->data;
    int result = pcre2_match(code, text->units, text->length, at, 0, data, NULL);
    if (result == PCRE2_ERROR_MATCHLIMIT || result == PCRE2_ERROR_DEPTHLIMIT || result == PCRE2_ERROR_HEAPLIMIT) {
        if (absent(p->pattern, text)) return PCRE2_ERROR_NOMATCH;
        int workspace[1024];
        int dfa = pcre2_dfa_match(code, text->units, text->length, at, 0, data, NULL, workspace, 1024);
        if (dfa == PCRE2_ERROR_NOMATCH) return dfa;
    }
    return result;
}

static I failed(int error) { return i_panic("Regular expression matching failed (%d).", error); }

I i_p_regex_is_match(I text, I pattern, Services *services) {
    I problem = 0;
    Pattern *p = compile(pattern, &problem);
    int found = p ? search(p, (String *) text, 0) : 0;
    i_drop(pattern);
    i_drop(text);
    if (!p) return invalid(problem);
    return found < 0 && found != PCRE2_ERROR_NOMATCH ? failed(found) : i_bool(found >= 0);
}

I i_p_regex_matches(I text, I pattern, I limit, Services *services) {
    I problem = 0;
    Pattern *p = compile(pattern, &problem);
    i_drop(pattern);
    int64_t count = i_to_int(limit);
    i_drop(limit);
    if (!p) {
        i_drop(text);
        return invalid(problem);
    }
    String *s = (String *) text;
    size_t at = 0;
    I result = i_array(0, 0);
    while (at <= (size_t) s->length && count > 0) {
        int found = search(p, s, at);
        if (found == PCRE2_ERROR_NOMATCH) break;
        if (found < 0) {
            i_drop(result);
            result = failed(found);
            break;
        }
        result = i_p_array_push(result, capture(s, p->data), NULL);
        size_t *pair = pcre2_get_ovector_pointer(p->data);
        at = pair[1] + (pair[0] == pair[1]);
        count--;
    }
    i_drop(text);
    return result;
}

I i_p_regex_replace(I text, I pattern, I replacement, Services *services) {
    I problem = 0;
    Pattern *p = compile(pattern, &problem);
    i_drop(pattern);
    if (!p) {
        i_drop(text);
        i_drop(replacement);
        return invalid(problem);
    }
    String *s = (String *) text, *change = (String *) replacement;
    size_t capacity = s->length + 64;
    int flags = PCRE2_SUBSTITUTE_GLOBAL | PCRE2_SUBSTITUTE_UNSET_EMPTY | PCRE2_SUBSTITUTE_OVERFLOW_LENGTH;
    I result = 0;
    for (int attempt = 0; attempt < 2; attempt++) {
        size_t length = capacity;
        String *out = (String *) i_string(capacity);
        int n = pcre2_substitute(p->code, s->units, s->length, 0, flags, NULL, NULL, change->units, change->length,
                                 out->units, &length);
        if (n >= 0) {
            out->length = (int64_t) length;
            result = (I) out;
            break;
        }
        i_drop((I) out);
        if (n != PCRE2_ERROR_NOMEMORY || length <= capacity || length > INT32_MAX) break;
        capacity = length;
    }
    i_drop(text);
    i_drop(replacement);
    return result ? result : i_panic("Invalid regular expression replacement.");
}

I i_p_regex_escape(I text, Services *services) {
    String *s = (String *) text;
    I result = i_string(0);
    for (int64_t i = 0; i < s->length; i++) {
        uint16_t c = s->units[i];
        if (c < 128 && strchr(".^$|()[]{}*+?\\# ", c) && c) result = i_append_ascii(result, "\\");
        result = i_append(result, &c, 1);
    }
    i_drop(text);
    return result;
}

// Reuse the Unicode data that patterns already use. The last matched group's
// index is the general category in the order specified by primitives/values.
I i_p_unicode_category(I code, Services *s) {
    int64_t n = i_to_int(code);
    i_drop(code);
    if (n < 0 || n > 0x10ffff) return i_panic("%lld is not a code point.", (long long) n);
    if (n >= 0xd800 && n <= 0xdfff) return i_int(16);
    static _Thread_local pcre2_code *categories;
    static _Thread_local pcre2_match_data *matches;
    if (!categories) {
        static const char pattern[] = "(\\p{Lu})|(\\p{Ll})|(\\p{Lt})|(\\p{Lm})|(\\p{Lo})|(\\p{Mn})|(\\p{Mc})|(\\p{Me})|"
                                      "(\\p{Nd})|(\\p{Nl})|(\\p{No})|(\\p{Zs})|(\\p{Zl})|(\\p{Zp})|(\\p{Cc})|(\\p{Cf})|"
                                      "(\\p{Cs})|(\\p{Co})|(\\p{Pc})|(\\p{Pd})|(\\p{Ps})|(\\p{Pe})|(\\p{Pi})|(\\p{Pf})|"
                                      "(\\p{Po})|(\\p{Sm})|(\\p{Sc})|(\\p{Sk})|(\\p{So})|(\\p{Cn})";
        PCRE2_SIZE offset;
        int error;
        uint16_t units[sizeof pattern];
        for (size_t i = 0; i < sizeof pattern; i++) units[i] = pattern[i];
        categories = pcre2_compile(units, sizeof pattern - 1, PCRE2_UTF, &error, &offset, NULL);
        if (categories) matches = pcre2_match_data_create_from_pattern(categories, NULL);
    }
    if (!matches) return i_panic("Cannot load Unicode categories.");
    uint16_t units[2] = {(uint16_t) n};
    if (n > 0xffff) {
        units[0] = 0xd800 + ((n - 0x10000) >> 10);
        units[1] = 0xdc00 + (n & 1023);
    }
    int found = pcre2_match(categories, units, n > 0xffff ? 2 : 1, 0, 0, matches, NULL);
    return found < 2 ? i_panic("Cannot determine Unicode category.") : i_int(found - 2);
}
