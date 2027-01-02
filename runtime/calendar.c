// SPDX-License-Identifier: GPL-3.0-or-later WITH AdditionRef-i-runtime-exception
// See RUNTIME-EXCEPTION for the additional permission for your programs.
#include "tasks.h"
#include <ctype.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

static const char *zoneinfo(void) {
    const char *directory = getenv("TZDIR");
#ifdef I_ZONEINFO
    if (!directory) directory = I_ZONEINFO;
#endif
    return directory;
}

static bool known(const char *name) {
    if (!name || !*name || *name == '/' || strstr(name, "..") || strchr(name, ':')) return false;
    if (!strcmp(name, "UTC")) return true;
    char file[PATH_MAX];
    const char *dir = zoneinfo();
    int n = snprintf(file, sizeof file, "%s/%s", dir ? dir : "/usr/share/zoneinfo", name);
    struct stat info;
    return n > 0 && n < (int) sizeof file && !stat(file, &info) && S_ISREG(info.st_mode);
}

I i_p_zone(I name, Services *s) {
    char *zone = i_c_string(name);
    bool valid = known(zone);
    free(zone);
    return i_bool(valid);
}

// The time zone belongs to the process, so this keeps the lock until 'leave'. Never call i or wait before that.
static char *enter(const char *zone) {
    i_lock();
    const char *value = getenv("TZ");
    char *old = value ? strdup(value) : NULL;
    char file[PATH_MAX + 1];
    const char *dir = zoneinfo();
    if (dir) {
        // Use the file that known() checked, even if libc ignores TZDIR.
        snprintf(file, sizeof file, ":%s/%s", dir, zone);
        zone = file;
    }
    if ((value && !old) || setenv("TZ", zone, 1)) abort();
    tzset();
    return old;
}

static void leave(char *old) {
    if (old) {
        setenv("TZ", old, 1);
        free(old);
    } else
        unsetenv("TZ");
    tzset();
    i_unlock();
}

static bool in_range(int64_t ms) { return ms >= INT64_C(-62135596800000) && ms <= INT64_C(253402300799999); }

static bool local(int64_t ms, const char *zone, const char *operation, struct tm *tm) {
    if (!known(zone)) {
        i_panic("time.%s: there is no time zone '%s'.", operation, zone ? zone : "");
        return false;
    }
    time_t seconds = ms / 1000 - (ms % 1000 < 0);
    if (in_range(ms)) {
        if (!strcmp(zone, "UTC")) return gmtime_r(&seconds, tm) != NULL;
        char *old = enter(zone);
        bool found = localtime_r(&seconds, tm) != NULL;
        leave(old);
        if (found) return true;
    }
    i_panic("time.%s: the instant is outside the years 1 to 9999.", operation);
    return false;
}

static bool equal_time(struct tm a, struct tm b) {
    return a.tm_year == b.tm_year && a.tm_mon == b.tm_mon && a.tm_mday == b.tm_mday && a.tm_hour == b.tm_hour &&
           a.tm_min == b.tm_min && a.tm_sec == b.tm_sec;
}

static bool valid(int64_t y, int64_t m, int64_t d, int64_t h, int64_t min, int64_t s, int64_t ms) {
    static const int days[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    bool leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0);
    return y >= 1 && y <= 9999 && m >= 1 && m <= 12 && d >= 1 && d <= days[m - 1] + (m == 2 && leap) && h >= 0 &&
           h <= 23 && min >= 0 && min <= 59 && s >= 0 && s <= 59 && ms >= 0 && ms <= 999;
}

static struct tm date(int year, int month, int day, int hour, int minute, int second) {
    return (struct tm) {.tm_year = year - 1900,
                        .tm_mon = month - 1,
                        .tm_mday = day,
                        .tm_hour = hour,
                        .tm_min = minute,
                        .tm_sec = second,
                        .tm_isdst = -1};
}

I i_p_instant(I year, I month, I day, I hour, I minute, I second, I millisecond, I name, Services *s) {
    int64_t y = i_to_int(year), m = i_to_int(month), d = i_to_int(day), h = i_to_int(hour);
    int64_t min = i_to_int(minute), sec = i_to_int(second), ms = i_to_int(millisecond);
    i_drop(year);
    i_drop(month);
    i_drop(day);
    i_drop(hour);
    i_drop(minute);
    i_drop(second);
    i_drop(millisecond);
    if (!valid(y, m, d, h, min, sec, ms)) {
        i_drop(name);
        return i_optional(0);
    }
    char *zone = i_c_string(name);
    if (!known(zone)) {
        I result = i_panic("time.instant: there is no time zone '%s'.", zone ? zone : "");
        free(zone);
        return result;
    }
    struct tm t = date((int) y, (int) m, (int) d, (int) h, (int) min, (int) sec);
    time_t earliest = INT64_MAX;
    if (!strcmp(zone, "UTC"))
        earliest = timegm(&t);
    else {
        // A skipped time has no inverse. A repeated time has two, and the earlier one wins.
        char *old = enter(zone);
        for (int dst = -1; dst <= 1; dst++) {
            struct tm candidate = t, again;
            candidate.tm_isdst = dst;
            time_t value = mktime(&candidate);
            if (value < earliest && localtime_r(&value, &again) && equal_time(t, again)) earliest = value;
        }
        leave(old);
    }
    free(zone);
    if (earliest == INT64_MAX || !in_range(earliest * 1000 + ms)) return i_optional(0);
    return i_optional(i_int(earliest * 1000 + ms));
}

static int digits(const char **p, int count) {
    int result = 0;
    while (count--) {
        if (!isdigit((unsigned char) **p)) return -1;
        result = 10 * result + *(*p)++ - '0';
    }
    return result;
}

static bool take(const char **p, char c) {
    if (**p != c) return false;
    (*p)++;
    return true;
}

static I iso(const char *p) {
    int y = digits(&p, 4), m = take(&p, '-') ? digits(&p, 2) : -1, d = take(&p, '-') ? digits(&p, 2) : -1;
    int h = 0, min = 0, sec = 0, ms = 0, offset = 0;
    if (take(&p, 'T')) {
        h = digits(&p, 2);
        min = take(&p, ':') ? digits(&p, 2) : -1;
        if (take(&p, ':')) {
            sec = digits(&p, 2);
            if (take(&p, '.')) {
                int n = 0;
                while (isdigit((unsigned char) *p)) {
                    if (n < 3) ms = ms * 10 + *p - '0';
                    n++;
                    p++;
                }
                if (!n || n > 7) return 0;
                while (n++ < 3) ms *= 10;
            }
        }
        if (!take(&p, 'Z') && (*p == '-' || *p == '+')) {
            int sign = *p++ == '-' ? -1 : 1;
            int hours = digits(&p, 2), minutes = take(&p, ':') ? digits(&p, 2) : -1;
            if (hours < 0 || hours > 14 || minutes < 0 || minutes > 59 || (hours == 14 && minutes)) return 0;
            offset = sign * (hours * 60 + minutes);
        }
    }
    if (*p || !valid(y, m, d, h, min, sec, ms)) return 0;
    struct tm t = date(y, m, d, h, min, sec);
    int64_t instant = (timegm(&t) - offset * 60) * 1000 + ms;
    return in_range(instant) ? i_int(instant) : 0;
}

I i_p_parse_iso(I text, Services *s) {
    char *p = i_c_string(text);
    I value = p ? iso(p) : 0;
    free(p);
    return i_optional(value);
}

I i_p_calendar(I time, I name, Services *s) {
    int64_t ms = i_to_int(time);
    i_drop(time);
    char *zone = i_c_string(name);
    struct tm tm;
    bool ok = local(ms, zone, "calendar", &tm);
    free(zone);
    if (!ok) return 0;
    int fields[] = {tm.tm_year + 1900,
                    tm.tm_mon + 1,
                    tm.tm_mday,
                    tm.tm_hour,
                    tm.tm_min,
                    tm.tm_sec,
                    (int) ((ms % 1000 + 1000) % 1000),
                    (tm.tm_wday + 6) % 7 + 1,
                    (int) (tm.tm_gmtoff / 60)};
    I result = i_array(9, 9);
    for (int i = 0; i < 9; i++) I_ITEM(result, i) = i_int(fields[i]);
    return result;
}

static void offset(FILE *out, int minutes, int count) {
    fputc(minutes < 0 ? '-' : '+', out);
    fprintf(out, "%0*d", count > 1 ? 2 : 1, abs(minutes) / 60);
    if (count > 2) fprintf(out, ":%02d", abs(minutes) % 60);
}

static void render(FILE *out, const char *p, struct tm t, int ms) {
    static const char *days[] = {"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"};
    static const char *months[] = {"January", "February", "March",     "April",   "May",      "June",
                                   "July",    "August",   "September", "October", "November", "December"};
    int minutes = (int) (t.tm_gmtoff / 60);
    if (!*p) {
        fprintf(out, "%04d-%02d-%02dT%02d:%02d:%02d", t.tm_year + 1900, t.tm_mon + 1, t.tm_mday, t.tm_hour, t.tm_min,
                t.tm_sec);
        if (ms) fprintf(out, ".%03d", ms);
        if (minutes)
            offset(out, minutes, 3);
        else
            fputc('Z', out);
        return;
    }
    while (*p) {
        char c = *p++;
        if (c == '\'' || c == '"') {
            while (*p && *p != c) fputc(*p++, out);
            if (*p) ++p;
            continue;
        }
        if (c == '\\' && *p) {
            fputc(*p++, out);
            continue;
        }
        if (!strchr("yMdHhmstfzFK", c)) {
            fputc(c, out);
            continue;
        }
        int n = 1;
        while (*p == c && n < 7) {
            ++n;
            ++p;
        }
        switch (c) {
        case 'y':
            fprintf(out, "%0*d", n, n > 2 ? t.tm_year + 1900 : (t.tm_year + 1900) % 100);
            break;
        case 'M':
            if (n >= 3)
                fprintf(out, "%.*s", n == 3 ? 3 : 10, months[t.tm_mon]);
            else
                fprintf(out, "%0*d", n, t.tm_mon + 1);
            break;
        case 'd':
            if (n >= 3)
                fprintf(out, "%.*s", n == 3 ? 3 : 10, days[t.tm_wday]);
            else
                fprintf(out, "%0*d", n, t.tm_mday);
            break;
        case 'H':
            fprintf(out, "%0*d", n, t.tm_hour);
            break;
        case 'h':
            fprintf(out, "%0*d", n, (t.tm_hour + 11) % 12 + 1);
            break;
        case 'm':
            fprintf(out, "%0*d", n, t.tm_min);
            break;
        case 's':
            fprintf(out, "%0*d", n, t.tm_sec);
            break;
        case 'f':
        case 'F': {
            char fraction[12];
            snprintf(fraction, sizeof fraction, "%03d0000", ms);
            if (c == 'F')
                while (n && fraction[n - 1] == '0') --n;
            fwrite(fraction, 1, n, out);
            break;
        }
        case 't':
            fprintf(out, "%.*s", n, t.tm_hour < 12 ? "AM" : "PM");
            break;
        case 'z':
            offset(out, minutes, n);
            break;
        case 'K':
            offset(out, minutes, 3);
            break;
        }
    }
}

I i_p_format_time(I time, I pattern, I name, Services *s) {
    int64_t ms = i_to_int(time);
    i_drop(time);
    char *zone = i_c_string(name);
    struct tm tm;
    bool ok = local(ms, zone, "format", &tm);
    free(zone);
    if (!ok) {
        i_drop(pattern);
        return 0;
    }
    char *p = i_c_string(pattern), *text = NULL;
    size_t length = 0;
    FILE *out = p ? open_memstream(&text, &length) : NULL;
    if (!out) {
        free(p);
        return i_panic("time.format: invalid pattern.");
    }
    render(out, p, tm, (int) ((ms % 1000 + 1000) % 1000));
    free(p);
    bool written = !ferror(out);
    if (fclose(out) || !written) {
        free(text);
        return i_panic("time.format: cannot write the date.");
    }
    I result = i_decode((uint8_t *) text, length);
    free(text);
    return result;
}

// A timestamp in a Protocol Buffers message keeps up to nine fractional places.
// Reuse the calendar parser for the whole seconds, including the UTC offset.
I i_p_moment(I text, Services *s) {
    char *source = i_c_string(text);
    I result = 0;
    if (!source || strlen(source) < 20 || (source[10] != 'T' && source[10] != 't')) goto done;
    source[10] = 'T';
    char *zone = source + 19;
    int nanos = 0;
    if (*zone == '.') {
        char *start = ++zone;
        while (zone - start < 9 && isdigit((unsigned char) *zone)) nanos = 10 * nanos + *zone++ - '0';
        if (zone == start) goto done;
        for (int n = (int) (zone - start); n < 9; n++) nanos *= 10;
    }
    if (*zone == 'z') *zone = 'Z';
    if (*zone != 'Z' && *zone != '+' && *zone != '-') goto done;
    memmove(source + 19, zone, strlen(zone) + 1);
    I moment = iso(source);
    if (!moment) goto done;
    result = i_set(i_shape(0, "", 2, 0, NULL));
    I_FIELD(result, 0) = i_int(i_to_int(moment) / 1000);
    I_FIELD(result, 1) = i_int(nanos);
    i_drop(moment);
done:
    free(source);
    return i_optional(result);
}

I i_p_moment_text(I moment, I fraction, Services *s) {
    int64_t seconds = i_to_int(moment), nanos = i_to_int(fraction);
    i_drop(moment);
    i_drop(fraction);
    if (seconds < -62135596800LL || seconds > 253402300799LL || nanos < 0 || nanos >= 1000000000) return i_optional(0);
    time_t t = (time_t) seconds;
    struct tm date;
    if (!gmtime_r(&t, &date)) return i_optional(0);
    char text[64], digits[16];
    snprintf(digits, sizeof(digits), ".%09d", (int) nanos);
    digits[nanos == 0 ? 0 : nanos % 1000000 == 0 ? 4 : nanos % 1000 == 0 ? 7 : 10] = 0;
    snprintf(text, sizeof(text), "%04d-%02d-%02dT%02d:%02d:%02d%sZ", date.tm_year + 1900, date.tm_mon + 1, date.tm_mday,
             date.tm_hour, date.tm_min, date.tm_sec, digits);
    return i_optional(i_text(text));
}

// Cron matches civil time. In this search an integer names a second of the
// calendar as if it were UTC, so a day is always exactly 86400 steps.
static bool contains(uint64_t mask, int unit) { return (mask >> unit) & 1; }

static time_t match_time(const uint64_t *fields, bool either, time_t start) {
    time_t limit = start + INT64_C(146097) * 86400;
    for (time_t t = start; t <= limit;) {
        struct tm tm;
        if (!gmtime_r(&t, &tm) || tm.tm_year > 8099) break;
        bool date = contains(fields[3], tm.tm_mday), weekday = contains(fields[5], tm.tm_wday);
        bool allowed = either ? (date || weekday) : (date && weekday);
        if (!contains(fields[4], tm.tm_mon + 1) || !allowed)
            t += 86400 - (tm.tm_hour * 3600 + tm.tm_min * 60 + tm.tm_sec);
        else if (!contains(fields[2], tm.tm_hour))
            t += 3600 - (tm.tm_min * 60 + tm.tm_sec);
        else if (!contains(fields[1], tm.tm_min))
            t += 60 - tm.tm_sec;
        else {
            uint64_t seconds = fields[0] >> tm.tm_sec;
            if (seconds) return t + __builtin_ctzll(seconds);
            t += 60 - tm.tm_sec;
        }
    }
    return INT64_MAX;
}

static time_t zone_offset(time_t utc) {
    struct tm tm;
    if (!localtime_r(&utc, &tm)) return 0;
    return tm.tm_gmtoff;
}

static time_t in_zone(const uint64_t *fields, bool either, bool elapsed, time_t start) {
    time_t early = zone_offset(start - 86400), late = zone_offset(start + 86400);
    time_t wall = start + (early < late ? early : late), best = INT64_MAX;
    for (;;) {
        wall = match_time(fields, either, wall);
        if (wall == INT64_MAX || (best != INT64_MAX && wall > best + 86400)) return best;
        time_t a = zone_offset(wall - 86400), b = zone_offset(wall + 86400);
        time_t first = wall - a, second = wall - b;
        bool before = zone_offset(first) == a, after = zone_offset(second) == b;
        // If the clocks skip this time, using the old offset moves it
        // forward by the gap. A repeated time has two valid offsets.
        if ((before || !after) && first >= start && first < best) best = first;
        if (after && (!before || elapsed) && second >= start && second < best) best = second;
        if (best != INT64_MAX && wall >= best + (a > b ? a : b)) return best;
        wall++;
    }
}

I i_p_following(I masks, I either, I elapsed, I after, I name, Services *s) {
    uint64_t fields[6];
    for (int j = 0; j < 6; j++) fields[j] = i_to_int(I_ITEM(masks, j));
    int64_t ms = i_to_int(after);
    bool any = either == i_true, both = elapsed == i_true;
    i_drop(masks);
    i_drop(either);
    i_drop(elapsed);
    i_drop(after);
    char *zone = i_c_string(name);
    if (!known(zone)) {
        I result = i_panic("cron.next: there is no time zone '%s'.", zone ? zone : "");
        free(zone);
        return result;
    }
    time_t start = ms / 1000 - (ms % 1000 < 0) + 1, result = INT64_MAX;
    if (in_range(ms)) {
        if (!strcmp(zone, "UTC"))
            result = match_time(fields, any, start);
        else {
            char *old = enter(zone);
            result = in_zone(fields, any, both, start);
            leave(old);
        }
    }
    free(zone);
    if (result == INT64_MAX || !in_range(result * 1000))
        return i_panic("cron.next: no time in years 1 to 9999 matches the schedule.");
    return i_int(result * 1000);
}
