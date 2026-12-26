#pragma once

#include "tr_wol.h"

#include <stdio.h>

static inline void wol_set_error(char *err_buf, size_t err_cap, int *http_status_out,
                                 int status, const char *msg) {
    if (http_status_out) *http_status_out = status;
    if (err_buf && err_cap > 0) {
        snprintf(err_buf, err_cap, "%s", msg ? msg : "");
    }
}
