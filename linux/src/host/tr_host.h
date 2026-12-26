#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    uint16_t port;              /* Local HTTP control port (0 = ephemeral, default 7442) */
    const char *web_dir;        /* Path to static web/ assets */
    bool headless;              /* Ensure a headless Hyprland output if no display exists */
    bool direct_mode;           /* Single-listener Direct mode (test helper; 0.0.0.0) */
    const char *direct_token;   /* Optional pre-set Direct Network token (auto-generated if NULL) */
    bool allow_local_offer;     /* Allow /api/offer from 127.0.0.1 (for local testing) */
} tr_host_config_t;

typedef struct tr_host tr_host_t;

tr_host_t *tr_host_create(const tr_host_config_t *cfg);
int tr_host_start(tr_host_t *host);
void tr_host_stop(tr_host_t *host);
void tr_host_destroy(tr_host_t *host);

uint16_t tr_host_http_port(const tr_host_t *host);
const char *tr_host_url(const tr_host_t *host);
const char *tr_host_direct_token(const tr_host_t *host);

int tr_host_generate_direct_token(char *out, size_t cap);
bool tr_host_is_short_direct_token(const char *token);
void tr_host_format_direct_share_url(const char *ip, uint16_t port, const char *token,
                                     char *out, size_t cap);
size_t tr_host_local_ipv4s(char out[][64], size_t max_out);

#ifdef __cplusplus
}
#endif
