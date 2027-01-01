# SPDX-License-Identifier: GPL-3.0-or-later
# Derive each diagnostic's link from the corresponding heading.
/^### [0-9]+\.[0-9]+\./ {
    section = $2
    sub(/\.$/, "", section)
    anchor = tolower(substr($0,5))
    gsub(/[^a-z0-9_ -]/, "", anchor)
    gsub(/ /, "-", anchor)
    printf "    {\"%s\",\"%s\"},\n", section, anchor
}
