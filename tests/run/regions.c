// SPDX-License-Identifier: GPL-3.0-or-later
#include "native.h"

// A set stores the labels in increasing order, independently of their order in the definition.
I person_description(I person, Services *s) {
    I age = i_p_show(i_keep(I_FIELD(person, 0)), s);
    I name = i_keep(I_FIELD(person, 1));
    i_drop(person);
    return i_p_concat(i_append_ascii(name, ", "), age, s);
}

I person_older(I person, Services *s) {
    I age = i_p_add(i_keep(I_FIELD(person, 0)), i_int(1), s);
    if (!age) {
        i_drop(person);
        return 0;
    }
    I result = i_set(((Set *) person)->shape);
    I_FIELD(result, 0) = age;
    I_FIELD(result, 1) = i_keep(I_FIELD(person, 1));
    i_drop(person);
    return result;
}
