#include "cli/tr_cli.h"
#include "host/tr_host.h"
#include "tr_settings.h"
#include "wol/tr_wol.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static bool load_direct_state(uint16_t host_port, bool *enabled_out, uint16_t *port_out,
                              char *tok_out, size_t tok_cap, bool *from_host_out) {
    if (from_host_out) *from_host_out = false;
    tr_jv_t *status = tr_cli_fetch_status(host_port, NULL);
    if (status) {
        const tr_jv_t *dn = tr_jv_get(status, "direct");
        if (tr_jv_is_obj(dn)) {
            if (enabled_out) *enabled_out = tr_jv_bool(tr_jv_get(dn, "enabled"), false);
            int64_t p = tr_jv_i64(tr_jv_get(dn, "port"), TR_DIRECT_DEFAULT_PORT);
            if (port_out) *port_out = (p > 0 && p <= 65535) ? (uint16_t)p : TR_DIRECT_DEFAULT_PORT;
            const char *tok = tr_jv_str(tr_jv_get(dn, "token"), "");
            if (tok_out && tok_cap > 0) snprintf(tok_out, tok_cap, "%s", tok);
            if (from_host_out) *from_host_out = true;
            tr_json_free(status);
            return true;
        }
        tr_json_free(status);
    }

    tr_direct_settings_t cfg;
    tr_settings_load_direct(&cfg);
    if (enabled_out) *enabled_out = tr_settings_resolve_direct_enabled(&cfg);
    if (port_out) *port_out = cfg.port ? cfg.port : TR_DIRECT_DEFAULT_PORT;
    if (tok_out && tok_cap > 0) snprintf(tok_out, tok_cap, "%s", cfg.token);
    return true;
}

static void print_direct_summary(bool enabled, uint16_t port, const char *token, bool offline) {
    if (offline) {
        printf("Direct:   %s (port %u; starts on next `tailremote start`)\n",
               enabled ? "enabled" : "disabled", (unsigned)port);
    } else {
        printf("Direct:   %s (port %u)\n",
               enabled ? "enabled" : "disabled", (unsigned)port);
    }
    if (token && token[0]) {
        printf("Token:    %s\n", token);
    }
    if (enabled && token && token[0]) {
        tr_cli_print_direct_urls(port, token);
    }
}

static void print_direct_usage(FILE *stream) {
    fprintf(stream, "Usage: tailremote direct on [--port N] | off | rotate-token | port <N> | status | token\n");
}

int tr_cli_cmd_direct(int argc, char **argv) {
    if (argc < 1) {
        return tr_cli_fail("Usage: tailremote direct on [--port N] | off | rotate-token | port <N> | status | token");
    }

    const char *action = argv[0];
    if (strcmp(action, "--help") == 0 || strcmp(action, "-h") == 0) {
        print_direct_usage(stdout);
        return 0;
    }

    uint16_t host_port = tr_cli_host_port();

    if (strcmp(action, "status") == 0) {
        if (argc > 1) return tr_cli_fail("Unexpected argument for `tailremote direct status`.");
        bool enabled = false;
        uint16_t port = TR_DIRECT_DEFAULT_PORT;
        char token[65] = {0};
        load_direct_state(host_port, &enabled, &port, token, sizeof(token), NULL);
        print_direct_summary(enabled, port, token, false);
        return 0;
    }

    if (strcmp(action, "token") == 0) {
        if (argc > 1) return tr_cli_fail("Unexpected argument for `tailremote direct token`.");
        char token[65] = {0};
        load_direct_state(host_port, NULL, NULL, token, sizeof(token), NULL);
        if (!token[0]) {
            return tr_cli_fail("No Direct Network token configured. Run `tailremote direct on` first.");
        }
        printf("%s\n", token);
        return 0;
    }

    bool has_enabled = false;
    bool set_enabled = false;
    bool has_port = false;
    int set_port = 0;
    bool rotate_token = false;

    if (strcmp(action, "on") == 0 || strcmp(action, "enable") == 0) {
        has_enabled = true;
        set_enabled = true;
        for (int i = 1; i < argc; ++i) {
            if (strcmp(argv[i], "--port") == 0) {
                if (i + 1 >= argc || !tr_cli_parse_int_strict(argv[++i], &set_port)) {
                    return tr_cli_fail("Invalid --port value.");
                }
                has_port = true;
            } else {
                char msg[160];
                snprintf(msg, sizeof(msg), "Unknown option: %s", argv[i]);
                return tr_cli_fail(msg);
            }
        }
    } else if (strcmp(action, "off") == 0 || strcmp(action, "disable") == 0) {
        if (argc > 1) return tr_cli_fail("Unexpected argument for `tailremote direct off`.");
        has_enabled = true;
        set_enabled = false;
    } else if (strcmp(action, "rotate-token") == 0 || strcmp(action, "rotate") == 0) {
        if (argc > 1) return tr_cli_fail("Unexpected argument for `tailremote direct rotate-token`.");
        rotate_token = true;
    } else if (strcmp(action, "port") == 0) {
        if (argc != 2 || !tr_cli_parse_int_strict(argv[1], &set_port)) {
            return tr_cli_fail("Usage: tailremote direct port <N>");
        }
        has_port = true;
    } else {
        char msg[160];
        snprintf(msg, sizeof(msg), "Unknown direct subcommand: %s", action);
        return tr_cli_fail(msg);
    }

    if (has_port && !tr_settings_is_valid_direct_port(set_port, host_port)) {
        return tr_cli_fail("Direct port must be between 1024 and 65535 and must not match the local control port.");
    }

    tr_jb_t jb;
    tr_jb_init(&jb, 128);
    tr_jb_obj_begin(&jb);
    if (has_enabled) tr_jb_kv_bool(&jb, "enabled", set_enabled);
    if (has_port) tr_jb_kv_int(&jb, "port", set_port);
    if (rotate_token) tr_jb_kv_bool(&jb, "rotateToken", true);
    tr_jb_obj_end(&jb);
    size_t jlen = 0;
    char *payload = tr_jb_take(&jb, &jlen);
    if (!payload) return tr_cli_fail("Out of memory.");

    int http_status = 0;
    char *resp_body = NULL;
    size_t resp_len = 0;
    tr_cli_http_err_t herr = tr_cli_local_http(host_port, "POST", "/api/direct", payload, 10000,
                                               &http_status, &resp_body, &resp_len);
    free(payload);

    if (herr == TR_CLI_HTTP_NOT_RUNNING) {
        free(resp_body);
        tr_direct_settings_t cfg;
        tr_settings_load_direct(&cfg);
        if (!cfg.has_enabled) {
            cfg.enabled = tr_settings_resolve_direct_enabled(&cfg);
        }
        if (cfg.port == 0) cfg.port = TR_DIRECT_DEFAULT_PORT;
        if (has_enabled) cfg.enabled = set_enabled;
        if (has_port) cfg.port = (uint16_t)set_port;
        if (rotate_token || (cfg.enabled && !cfg.token[0])) {
            char prev_tok[65];
            snprintf(prev_tok, sizeof(prev_tok), "%s", cfg.token);
            bool generated = false;
            for (int attempt = 0; attempt < 4; ++attempt) {
                if (tr_host_generate_direct_token(cfg.token, sizeof(cfg.token)) == 0) {
                    generated = true;
                    if (!rotate_token || strcmp(cfg.token, prev_tok) != 0) break;
                }
            }
            if (!generated) {
                return tr_cli_fail("Failed to generate Direct Network token.");
            }
        }
        if (!tr_settings_save_direct(&cfg)) {
            return tr_cli_fail("Could not save Direct Network settings.");
        }
        print_direct_summary(cfg.enabled, cfg.port, cfg.token, true);
        return 0;
    }

    if (herr == TR_CLI_HTTP_TIMEOUT) {
        free(resp_body);
        return tr_cli_fail("Timed out waiting for TailRemote host to update Direct Network settings.");
    }
    if (herr != TR_CLI_HTTP_OK) {
        free(resp_body);
        return tr_cli_fail("Could not communicate with local TailRemote host.");
    }

    if (http_status != 200) {
        char emsg[256] = {0};
        tr_cli_extract_error(resp_body, resp_len, emsg, sizeof(emsg));
        free(resp_body);
        return tr_cli_fail(emsg[0] ? emsg : "Could not update Direct Network settings.");
    }

    tr_jv_t *parsed = tr_json_parse(resp_body ? resp_body : "", resp_len);
    free(resp_body);
    if (!tr_jv_is_obj(parsed)) {
        tr_json_free(parsed);
        return tr_cli_fail("Could not update Direct Network settings.");
    }

    bool enabled = tr_jv_bool(tr_jv_get(parsed, "enabled"), false);
    int64_t p = tr_jv_i64(tr_jv_get(parsed, "port"), TR_DIRECT_DEFAULT_PORT);
    uint16_t port = (p > 0 && p <= 65535) ? (uint16_t)p : TR_DIRECT_DEFAULT_PORT;
    const char *token = tr_jv_str(tr_jv_get(parsed, "token"), "");
    print_direct_summary(enabled, port, token, false);
    tr_json_free(parsed);
    return 0;
}

int tr_cli_cmd_wake(int argc, char **argv) {
    const char *target = NULL;
    const char *broadcast = NULL;

    for (int i = 0; i < argc; ++i) {
        const char *arg = argv[i];
        if (strcmp(arg, "--broadcast") == 0) {
            if (i + 1 >= argc) {
                return tr_cli_fail("Missing IPv4 address after --broadcast.");
            }
            broadcast = argv[++i];
        } else if (strcmp(arg, "--help") == 0 || strcmp(arg, "-h") == 0) {
            printf("Usage: tailremote wake <mac> [--broadcast <ip>]\n");
            return 0;
        } else if (arg[0] == '-') {
            char msg[160];
            snprintf(msg, sizeof(msg), "Unknown flag: %s", arg);
            return tr_cli_fail(msg);
        } else if (!target) {
            target = arg;
        } else {
            char msg[160];
            snprintf(msg, sizeof(msg), "Unexpected argument: %s", arg);
            return tr_cli_fail(msg);
        }
    }

    if (!target || !target[0]) {
        return tr_cli_fail("Usage: tailremote wake <mac> [--broadcast <ip>]");
    }
    if (broadcast && !tr_wol_is_valid_broadcast_ipv4(broadcast)) {
        char msg[160];
        snprintf(msg, sizeof(msg), "Invalid broadcast IPv4 address: %s", broadcast);
        return tr_cli_fail(msg);
    }

    char norm_mac[18];
    if (!tr_wol_normalize_mac(target, norm_mac)) {
        char msg[192];
        snprintf(msg, sizeof(msg),
                 "Invalid MAC address '%s'. Expected XX:XX:XX:XX:XX:XX.", target);
        return tr_cli_fail(msg);
    }

    char local_name[128] = {0};
    if (gethostname(local_name, sizeof(local_name) - 1) != 0 || !local_name[0]) {
        snprintf(local_name, sizeof(local_name), "this host");
    }

    tr_lan_iface_t lans[16];
    size_t lan_n = tr_wol_active_lan_interfaces(lans, 16);
    char err[192] = {0};
    int status = 0;
    if (tr_wol_send_magic_packet(norm_mac, broadcast, lans, lan_n,
                                 err, sizeof(err), &status) != 0) {
        return tr_cli_fail(err[0] ? err : "Could not send Wake-on-LAN packet.");
    }
    printf("Wake packet sent via %s (%s).\n", local_name, norm_mac);
    return 0;
}
