#include "host/tr_host_internal.h"
#include "tr_json.h"
#include "tr_settings.h"

#undef NDEBUG
#include <arpa/inet.h>
#include <assert.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

void tr_transfer_clipboard_begin(tr_transfer_t *t) { (void)t; }
void tr_transfer_clipboard_suppress(tr_transfer_t *t) { (void)t; }
void tr_transfer_download(tr_transfer_t *t, tailhttp_conn_t *conn, const tailhttp_req_t *req) {
    (void)t; (void)req;
    tailhttp_send_error(conn, 404, "File is no longer available.", NULL, false);
}

uint64_t tr_host_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000 + (uint64_t)ts.tv_nsec / 1000000;
}
int tr_host_generate_direct_token(char *out, size_t cap) { snprintf(out, cap, "A3K9M7"); return 0; }
bool tr_host_direct_token_matches(const char *candidate, const char *expected) {
    return candidate && expected && strcmp(candidate, expected) == 0;
}
size_t tr_host_local_ipv4s(char out[][64], size_t max_out) {
    if (!out || max_out == 0) return 0;
    snprintf(out[0], 64, "127.0.0.1");
    return 1;
}
void tr_host_format_direct_share_url(const char *ip, uint16_t port, const char *token,
                                     char *out, size_t cap) {
    snprintf(out, cap, "http://%s:%u/t/%s", ip, (unsigned)port, token ? token : "");
}
void tr_host_refresh_idle_inhibit_locked(tr_host_t *host) { (void)host; }
void tr_host_sync_sleep_inhibit(tr_host_t *host) { (void)host; }
void tr_host_sync_direct_mdns(tr_host_t *host) { (void)host; }
bool tr_host_detach_session_locked(tr_host_t *host, tr_session_t *s) { (void)host; (void)s; return false; }
void tr_host_wake_reaper(tr_host_t *host) { (void)host; }
bool tr_host_update_idle_state_locked(tr_host_t *host) { (void)host; return false; }
void tr_host_teardown_session_resources(tr_session_t *s) { (void)s; }
void tr_host_handle_status(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r, bool d) {
    (void)h; (void)r; (void)d;
    tailhttp_send_json(c, 200, "{}", 2, NULL);
}
void tr_host_handle_update_install(tr_host_t *h, tailhttp_conn_t *c) {
    (void)h;
    tailhttp_send_error(c, 409, "No update.", NULL, false);
}
void tr_host_handle_index_html(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r,
                               bool d, bool i, const char *e) {
    (void)h; (void)r; (void)d; (void)i; (void)e;
    tailhttp_send_bytes(c, 200, "text/html", "", 0, NULL);
}
void tr_host_handle_device(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r, bool d) {
    (void)h; (void)r; (void)d;
    tailhttp_send_json(c, 200, "{}", 2, NULL);
}
void tr_host_handle_wake(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r, bool d, bool l) {
    (void)h; (void)r; (void)d; (void)l;
    tailhttp_send_json(c, 200, "{}", 2, NULL);
}
void tr_host_handle_unlock(tr_host_t *host, tailhttp_conn_t *conn, const tailhttp_req_t *req) {
    (void)host; (void)req;
    tailhttp_send_json(conn, 200, "{}", 2, NULL);
}
void tr_host_handle_offer(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r, bool d, uint64_t g) {
    (void)h; (void)r; (void)d; (void)g;
    tailhttp_send_error(c, 400, "stub", NULL, false);
}
void tr_host_handle_control_state(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r, bool d) {
    (void)h; (void)r; (void)d;
    tailhttp_send_json(c, 200, "{}", 2, NULL);
}
void tr_host_handle_session_routes(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r, bool d) {
    (void)h; (void)r; (void)d;
    tailhttp_send_error(c, 404, "stub", NULL, false);
}
void tr_host_handle_displays(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r) {
    (void)h; (void)r;
    tailhttp_send_error(c, 404, "stub", NULL, false);
}
void tr_host_handle_drop_target(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r) {
    (void)h; (void)r;
    tailhttp_send_error(c, 404, "stub", NULL, false);
}
void tr_host_handle_clipboard(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r) {
    (void)h; (void)r;
    tailhttp_send_error(c, 404, "stub", NULL, false);
}
void tr_host_handle_upload(tr_host_t *h, tailhttp_conn_t *c, const tailhttp_req_t *r) {
    (void)h; (void)r;
    tailhttp_send_error(c, 404, "stub", NULL, false);
}

typedef struct {
    int status;
    char body[4096];
} http_reply_t;

static http_reply_t send_http(uint16_t port, const char *raw_req) {
    http_reply_t rep;
    memset(&rep, 0, sizeof(rep));
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    assert(fd >= 0);
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    assert(inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr) == 1);
    assert(connect(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0);
    size_t len = strlen(raw_req), off = 0;
    while (off < len) {
        ssize_t n = write(fd, raw_req + off, len - off);
        assert(n > 0);
        off += (size_t)n;
    }
    char buf[8192];
    size_t total = 0;
    while (total + 1 < sizeof(buf)) {
        ssize_t n = read(fd, buf + total, sizeof(buf) - 1 - total);
        if (n <= 0) break;
        total += (size_t)n;
    }
    buf[total] = '\0';
    close(fd);
    char *sp = strchr(buf, ' ');
    if (sp) rep.status = atoi(sp + 1);
    char *sep = strstr(buf, "\r\n\r\n");
    if (sep) snprintf(rep.body, sizeof(rep.body), "%s", sep + 4);
    return rep;
}

int main(void) {
    alarm(20);
    char tmpl[] = "/tmp/tr-direct-http-auth-XXXXXX";
    char *dir = mkdtemp(tmpl);
    assert(dir != NULL);
    char settings_path[512];
    snprintf(settings_path, sizeof(settings_path), "%s/settings.json", dir);
    assert(setenv("TAILREMOTE_SETTINGS_PATH", settings_path, 1) == 0);

    tr_host_t *host = (tr_host_t *)calloc(1, sizeof(*host));
    assert(host != NULL);
    pthread_mutex_init(&host->mu, NULL);
    pthread_mutex_init(&host->direct_ctrl_mu, NULL);
    snprintf(host->local_key, sizeof(host->local_key),
             "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef");
    snprintf(host->direct_token, sizeof(host->direct_token), "A3K9M7");
    assert(tr_host_start_http(host) == 0);
    uint16_t main_port = tailhttp_port(host->http);
    host->direct_http = tr_host_start_direct_listener(host, 0);
    assert(host->direct_http != NULL);
    uint16_t direct_port = tailhttp_port(host->direct_http);

    char req[1024];
    snprintf(req, sizeof(req),
             "POST /api/unlock HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nOrigin: http://127.0.0.1:%u\r\n"
             "Content-Length: 2\r\nConnection: close\r\n\r\n{}",
             (unsigned)direct_port, (unsigned)direct_port);
    assert(send_http(direct_port, req).status == 401);

    snprintf(req, sizeof(req),
             "POST /api/unlock HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nOrigin: https://other.example\r\n"
             "Cookie: tr_auth=%s\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}",
             (unsigned)direct_port, host->direct_token);
    assert(send_http(direct_port, req).status == 403);

    snprintf(req, sizeof(req),
             "POST /api/unlock HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nOrigin: http://127.0.0.1:%u\r\n"
             "Cookie: tr_auth=%s\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}",
             (unsigned)direct_port, (unsigned)direct_port, host->direct_token);
    assert(send_http(direct_port, req).status == 200);

    snprintf(req, sizeof(req), "GET /api/status HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n\r\n",
             (unsigned)direct_port);
    assert(send_http(direct_port, req).status == 401);

    snprintf(req, sizeof(req),
             "GET /t/%s HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n\r\n",
             host->direct_token, (unsigned)direct_port);
    assert(send_http(direct_port, req).status == 302);

    snprintf(req, sizeof(req),
             "GET /api/peers HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nCookie: tr_auth=%s\r\nConnection: close\r\n\r\n",
             (unsigned)direct_port, host->direct_token);
    assert(send_http(direct_port, req).status == 404);

    snprintf(req, sizeof(req),
             "GET /api/status HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nConnection: close\r\n\r\n",
             (unsigned)main_port);
    assert(send_http(main_port, req).status == 403);

    snprintf(req, sizeof(req),
             "GET /api/status HTTP/1.1\r\nHost: linux.example:8000\r\nConnection: close\r\n\r\n");
    assert(send_http(main_port, req).status == 403);

    snprintf(req, sizeof(req),
             "POST /api/direct HTTP/1.1\r\nHost: 127.0.0.1:%u\r\nOrigin: http://127.0.0.1:%u\r\n"
             "Cookie: tr_auth=%s\r\nContent-Length: 17\r\nConnection: close\r\n\r\n{\"enabled\":false}",
             (unsigned)direct_port, (unsigned)direct_port, host->direct_token);
    assert(send_http(direct_port, req).status == 403);

    tailhttp_stop(host->direct_http);
    tailhttp_destroy(host->direct_http);
    tailhttp_stop(host->http);
    tailhttp_destroy(host->http);
    pthread_mutex_destroy(&host->direct_ctrl_mu);
    pthread_mutex_destroy(&host->mu);
    free(host);
    assert(unlink(settings_path) == 0 || true);
    (void)rmdir(dir);
    unsetenv("TAILREMOTE_SETTINGS_PATH");
    printf("test_direct_http_auth: PASS\n");
    return 0;
}
