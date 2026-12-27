#include "tr_host_internal.h"
#include "capture/drm/tr_capture_hdr_display.h"
#include "capture/tr_portal_session.h"
#include "tr_settings.h"
#include "panel/tr_panel_state.h"
#include "wol/tr_wol.h"

#include <fcntl.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

static void write_update_json(tr_jb_t *jb, const tr_update_info_t *upd, const char *error, bool launching) {
    tr_jb_obj_begin(jb);
    tr_jb_kv_str(jb, "current", TAILREMOTE_VERSION);
    tr_jb_kv_str(jb, "state", error && error[0] ? "error" :
                   upd && upd->available && upd->latest[0] ? "available" : "idle");
    tr_jb_kv_bool(jb, "launching", launching);
    if (error && error[0]) tr_jb_kv_str(jb, "error", error);
    if (upd && upd->available && upd->latest[0]) {
        tr_jb_kv_str(jb, "available", upd->latest);
        tr_jb_kv_str(jb, "latest", upd->latest);
        if (upd->notes[0]) tr_jb_kv_str(jb, "notes", upd->notes);
        if (upd->release_url[0]) tr_jb_kv_str(jb, "releaseUrl", upd->release_url);
        if (upd->pkg_url[0]) tr_jb_kv_str(jb, "pkgUrl", upd->pkg_url);
        if (upd->sha256[0]) tr_jb_kv_str(jb, "sha256", upd->sha256);
    }
    tr_jb_obj_end(jb);
}

static char *build_status_json(tr_host_t *host, const tailhttp_req_t *req, bool is_direct_req, size_t *out_len) {
    tr_display_t displays[TR_MAX_DISPLAYS];
    int disp_count = tr_capture_list_displays_cached(displays, TR_MAX_DISPLAYS);
    if (disp_count < 0) disp_count = 0;
    tr_capture_backend_t backend = tr_capture_detect_backend();
    bool display_hdr[TR_MAX_DISPLAYS];
    for (int i = 0; i < disp_count; ++i)
        display_hdr[i] = backend == TR_CAPTURE_BACKEND_PORTAL &&
            tr_capture_display_hdr(&displays[i]) && tr_encoder_supports_hdr10();

    bool local = tr_host_is_local_request(host, req, is_direct_req);
    bool hevc = tr_encoder_supports_hevc();
    bool cap_vdisp = tr_capture_supports_virtual_display();
    bool cap_modes = cap_vdisp;
    if (!cap_vdisp && backend == TR_CAPTURE_BACKEND_PORTAL) {
        tr_portal_vdisp_caps_t pcaps = tr_portal_detect_vdisp_caps();
        cap_vdisp = pcaps.virtual_displays;
        cap_modes = pcaps.display_modes;
    }

    bool launch_at_login = tr_panel_autostart_is_enabled();
    char device_id[64] = {0};
    bool has_device_id = !host->cfg.direct_mode &&
                         tr_settings_load_or_create_device_id(device_id, sizeof(device_id));
    tr_jb_t jb;
    tr_jb_init(&jb, 2048);
    tr_jb_obj_begin(&jb);

    pthread_mutex_lock(&host->mu);
    if (has_device_id) tr_jb_kv_str(&jb, "deviceId", device_id);
    tr_jb_kv_str(&jb, "name", host->hostname);
    tr_jb_kv_str(&jb, "platform", "linux");
    tr_jb_kv_str(&jb, "deviceType", host->device_type ? host->device_type : "desktop");
    tr_jb_kv_str(&jb, "language", "en");
    tr_jb_kv_str(&jb, "url", host->url);
    tr_jb_kv_bool(&jb, "screenRecording", disp_count > 0);
    if (disp_count == 0 && backend == TR_CAPTURE_BACKEND_NONE && !cap_vdisp) {
        tr_jb_kv_bool(&jb, "desktopSessionUnavailable", true);
        if (geteuid() == 0) tr_jb_kv_bool(&jb, "runningAsRoot", true);
    }
    tr_jb_kv_bool(&jb, "accessibility", true);
    tr_jb_kv_bool(&jb, "stylus", tr_stylus_uinput_available());

    tr_jb_kv_arr_begin(&jb, "codecs");
    if (hevc) tr_jb_str(&jb, "H265");
    tr_jb_str(&jb, "H264");
    tr_jb_arr_end(&jb);

    tr_jb_kv_bool(&jb, "sameDevice", local && !host->cfg.allow_local_offer);
    tr_jb_kv_bool(&jb, "localSettings", local);

    tr_jb_kv_arr_begin(&jb, "displays");
    for (int i = 0; i < disp_count; ++i) {
        tr_host_write_display_json(&jb, &displays[i], display_hdr[i], backend);
    }
    tr_jb_arr_end(&jb);

    uint64_t active_count = 0;
    for (int i = 0; i < TR_MAX_SESSIONS; ++i) {
        if (host->sessions[i]) active_count++;
    }
    tr_jb_kv_uint(&jb, "connections", active_count);
    tr_jb_kv_bool(&jb, "launchAtLogin", launch_at_login);
    tr_jb_kv_bool(&jb, "remoteUnlock", host->can_unlock);
    tr_jb_kv_bool(&jb, "canUnlock", host->can_unlock);
    tr_jb_kv_bool(&jb, "sessionLocked", host->session_locked);
    tr_jb_kv_bool(&jb, "displayModes", cap_modes);
    tr_jb_kv_bool(&jb, "virtualDisplays", cap_vdisp);
    tr_jb_kv_bool(&jb, "virtualDisplayDriverInstalled", cap_vdisp);

    tr_jb_kv_arr_begin(&jb, "sessions");
    for (int i = 0; i < TR_MAX_SESSIONS; ++i) {
        tr_session_t *s = host->sessions[i];
        if (!s) continue;
        tailrtc_stats_t rstats;
        memset(&rstats, 0, sizeof(rstats));
        if (s->rtc) tailrtc_get_stats(s->rtc, &rstats);

        pthread_mutex_lock(&s->media_mu);
        uint32_t frame_w = s->frame_width;
        uint32_t frame_h = s->frame_height;
        char backend[sizeof(s->backend)];
        memcpy(backend, s->backend, sizeof(backend));
        pthread_mutex_unlock(&s->media_mu);

        tr_jb_obj_begin(&jb);
        tr_jb_kv_str(&jb, "id", s->id);
        if (s->owner[0]) tr_jb_kv_str(&jb, "clientIp", s->owner);
        tr_jb_kv_bool(&jb, "direct", s->direct);
        tr_jb_kv_str(&jb, "connectionState", rstats.connected ? "connected" : "connecting");
        tr_jb_kv_str(&jb, "iceState", rstats.ice_connected ? "connected" : "checking");
        tr_jb_kv_uint(&jb, "width", frame_w);
        tr_jb_kv_uint(&jb, "height", frame_h);
        tr_jb_kv_int(&jb, "fps", s->fps);
        tr_jb_kv_uint(&jb, "framesEncoded", atomic_load(&s->frames_encoded));
        if (backend[0]) tr_jb_kv_str(&jb, "encoder", backend);
        tr_jb_kv_str(&jb, "capture", atomic_load(&s->capture_dmabuf) ? "dmabuf" : "shm");
        tr_jb_obj_end(&jb);
    }
    tr_jb_arr_end(&jb);

    if (host->session_locked) {
        tr_jb_kv_str(&jb, "lastSessionErrorCode", "session-locked");
        tr_jb_kv_str(&jb, "lastSessionError", "The host is locked. Unlock it on the host, then reconnect.");
    } else if (host->last_session_error[0]) {
        tr_jb_kv_str(&jb, "lastSessionError", host->last_session_error);
    }

    tr_jb_key(&jb, "update");
    write_update_json(&jb, &host->update, host->update_error, host->update_launching);

    if (local) {
        bool dn_enabled = host->cfg.direct_mode || host->direct_http != NULL;
        uint16_t dn_port = host->cfg.direct_mode
                               ? (host->http ? tailhttp_port(host->http) : host->cfg.port)
                               : (host->direct_port ? host->direct_port : TR_DIRECT_DEFAULT_PORT);
        tr_jb_kv_obj_begin(&jb, "direct");
        tr_jb_kv_bool(&jb, "enabled", dn_enabled);
        tr_jb_kv_uint(&jb, "port", dn_port);
        tr_jb_kv_str(&jb, "token", host->direct_token);
        if (!host->cfg.direct_mode && host->direct_error[0]) tr_jb_kv_str(&jb, "error", host->direct_error);
        tr_jb_obj_end(&jb);
    }

    if (host->omarchy.detected) {
        tr_jb_kv_obj_begin(&jb, "omarchy");
        tr_jb_kv_str(&jb, "theme", host->omarchy.theme_name);
        if (host->omarchy.bg[0]) tr_jb_kv_str(&jb, "bg", host->omarchy.bg);
        if (host->omarchy.fg[0]) tr_jb_kv_str(&jb, "fg", host->omarchy.fg);
        if (host->omarchy.accent[0]) tr_jb_kv_str(&jb, "accent", host->omarchy.accent);
        if (host->omarchy.surface[0]) tr_jb_kv_str(&jb, "surface", host->omarchy.surface);
        tr_jb_obj_end(&jb);
    }
    pthread_mutex_unlock(&host->mu);

    tr_lan_iface_t lans[16];
    size_t lan_n = tr_wol_active_lan_interfaces(lans, 16);
    tr_jb_kv_arr_begin(&jb, "lan");
    for (size_t i = 0; i < lan_n; ++i) {
        tr_jb_obj_begin(&jb);
        tr_jb_kv_str(&jb, "mac", lans[i].mac);
        tr_jb_kv_str(&jb, "ip", lans[i].ip);
        tr_jb_kv_str(&jb, "broadcast", lans[i].broadcast);
        tr_jb_kv_str(&jb, "subnet", lans[i].subnet);
        tr_jb_obj_end(&jb);
    }
    tr_jb_arr_end(&jb);

    tr_jb_obj_end(&jb);
    return tr_jb_take(&jb, out_len);
}

static void request_update_refresh(tr_host_t *host) {
    pthread_mutex_lock(&host->mu);
    uint64_t now = tr_host_now_ms();
    bool stale = !host->update_checked_ms || now - host->update_checked_ms >= 300000ULL;
    if (stale) host->update_refresh_requested = true;
    pthread_mutex_unlock(&host->mu);
    if (stale) {
        pthread_mutex_lock(&host->reaper_mu);
        pthread_cond_signal(&host->reaper_cv);
        pthread_mutex_unlock(&host->reaper_mu);
    }
}

void tr_host_handle_status(tr_host_t *host, tailhttp_conn_t *conn,
                           const tailhttp_req_t *req, bool is_direct_req) {
    request_update_refresh(host);
    tr_host_reap_stale_sessions(host);
    size_t jlen = 0;
    char *json = build_status_json(host, req, is_direct_req, &jlen);
    tailhttp_send_json(conn, 200, json, jlen, NULL);
    free(json);
}

#define TR_UPDATE_LAUNCH_COOLDOWN_MS 15000ULL

void tr_host_handle_update_install(tr_host_t *host, tailhttp_conn_t *conn) {
    tr_update_info_t upd;
    bool already_launched = false;
    bool launching = false;
    bool supported = (tr_update_platform_key() != NULL);

    pthread_mutex_lock(&host->mu);
    uint64_t now = tr_host_now_ms();
    upd = host->update;
    if (upd.available && upd.latest[0] && supported) {
        if (host->update_launching ||
            (host->update_launch_ms > 0 &&
             (now < host->update_launch_ms ||
              now - host->update_launch_ms < TR_UPDATE_LAUNCH_COOLDOWN_MS))) {
            already_launched = true;
        } else {
            host->update_launching = true;
            host->update_install_requested = true;
            host->update_error[0] = '\0';
        }
    }
    launching = host->update_launching;
    pthread_mutex_unlock(&host->mu);

    if (!upd.available || !upd.latest[0]) {
        tailhttp_send_error(conn, 409, "No update available.", NULL, false);
        return;
    }
    if (!supported) {
        tailhttp_send_error(
            conn, 409,
            "Automatic updates are not available on this system. Download the latest release from GitHub.",
            NULL, false);
        return;
    }

    if (!already_launched) {
        pthread_mutex_lock(&host->reaper_mu);
        pthread_cond_signal(&host->reaper_cv);
        pthread_mutex_unlock(&host->reaper_mu);
    }

    tr_jb_t jb;
    tr_jb_init(&jb, 512);
    tr_jb_obj_begin(&jb);
    tr_jb_kv_bool(&jb, "ok", true);
    tr_jb_kv_bool(&jb, "queued", !already_launched);
    tr_jb_kv_bool(&jb, "launched", false);
    tr_jb_key(&jb, "update");
    write_update_json(&jb, &upd, NULL, launching);
    tr_jb_obj_end(&jb);
    size_t jlen = 0;
    char *json = tr_jb_take(&jb, &jlen);
    if (!json) {
        tailhttp_send_error(conn, 500, "Out of memory", NULL, false);
        return;
    }
    tailhttp_send_json(conn, 200, json, jlen, NULL);
    free(json);
}

void tr_host_handle_index_html(tr_host_t *host, tailhttp_conn_t *conn, const tailhttp_req_t *req,
                               bool is_direct_req, bool inline_status, const char *extra_headers) {
    request_update_refresh(host);
    static const char kFrameHeaders[] =
        "X-Frame-Options: DENY\r\n"
        "Content-Security-Policy: frame-ancestors 'none'\r\n";
    char hdr_buf[512];
    const char *base_hdrs = extra_headers ? extra_headers : "Cache-Control: no-store\r\n";
    snprintf(hdr_buf, sizeof(hdr_buf), "%s%s", base_hdrs, kFrameHeaders);

    char idx_path[PATH_MAX];
    snprintf(idx_path, sizeof(idx_path), "%s/index.html", host->web_dir);
    if (!inline_status || strcmp(req->method, "GET") != 0) {
        if (tailhttp_send_file(conn, idx_path, "text/html; charset=utf-8", hdr_buf) != 0) {
            tailhttp_send_error(conn, 404, "Web UI index.html not found", NULL, false);
        }
        return;
    }

    int fd = open(idx_path, O_RDONLY);
    if (fd < 0) {
        tailhttp_send_error(conn, 404, "Web UI index.html not found", NULL, false);
        return;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || st.st_size <= 0 || st.st_size > 512 * 1024) {
        close(fd);
        tailhttp_send_error(conn, 404, "Web UI index.html not found", NULL, false);
        return;
    }
    char *html = (char *)malloc((size_t)st.st_size + 1);
    if (!html) {
        close(fd);
        tailhttp_send_error(conn, 500, "Out of memory", NULL, false);
        return;
    }
    ssize_t r = read(fd, html, (size_t)st.st_size);
    close(fd);
    if (r != st.st_size) {
        free(html);
        tailhttp_send_error(conn, 500, "Failed to read index.html", NULL, false);
        return;
    }
    html[r] = '\0';

    char *script_pos = strstr(html, "<script");
    if (!script_pos) {
        tailhttp_send_bytes(conn, 200, "text/html; charset=utf-8", html, (size_t)r, hdr_buf);
        free(html);
        return;
    }

    size_t status_len = 0;
    char *status_json = build_status_json(host, req, is_direct_req, &status_len);
    size_t safe_len = 0;
    char *safe_json = status_json ? tr_json_escape_inline_script(status_json, status_len, &safe_len) : NULL;
    free(status_json);

    if (!safe_json) {
        tailhttp_send_bytes(conn, 200, "text/html; charset=utf-8", html, (size_t)r, hdr_buf);
        free(html);
        return;
    }

    const char *prefix = "<script>window.__trInitialStatus=";
    const char *suffix = ";</script>";
    size_t head_len = (size_t)(script_pos - html);
    size_t tail_len = (size_t)r - head_len;
    size_t total = head_len + strlen(prefix) + safe_len + strlen(suffix) + tail_len;
    char *out = (char *)malloc(total + 1);
    if (out) {
        char *w = out;
        memcpy(w, html, head_len); w += head_len;
        memcpy(w, prefix, strlen(prefix)); w += strlen(prefix);
        memcpy(w, safe_json, safe_len); w += safe_len;
        memcpy(w, suffix, strlen(suffix)); w += strlen(suffix);
        memcpy(w, script_pos, tail_len); w += tail_len;
        *w = '\0';
        tailhttp_send_bytes(conn, 200, "text/html; charset=utf-8", out, total, hdr_buf);
        free(out);
    } else {
        tailhttp_send_bytes(conn, 200, "text/html; charset=utf-8", html, (size_t)r, hdr_buf);
    }
    free(safe_json);
    free(html);
}

void tr_host_handle_device(tr_host_t *host, tailhttp_conn_t *conn,
                           const tailhttp_req_t *req, bool is_direct_req) {
    char caller[64];
    tr_host_get_caller_ip(host, req, is_direct_req, caller, sizeof(caller));
    tr_host_reap_stale_sessions(host);
    bool viewing = false;
    char hostname[128] = {0};
    pthread_mutex_lock(&host->mu);
    snprintf(hostname, sizeof(hostname), "%s", host->hostname);
    for (int i = 0; i < TR_MAX_SESSIONS; ++i) {
        if (host->sessions[i] && strcmp(host->sessions[i]->owner, caller) == 0) {
            viewing = true;
            break;
        }
    }
    pthread_mutex_unlock(&host->mu);
    tr_jb_t jb;
    tr_jb_init(&jb, 256);
    tr_jb_obj_begin(&jb);
    char device_id[64] = {0};
    tr_jb_kv_str(&jb, "service", "tailremote");
    if (!host->cfg.direct_mode && tr_settings_load_or_create_device_id(device_id, sizeof(device_id))) {
        tr_jb_kv_str(&jb, "deviceId", device_id);
    }
    tr_jb_kv_str(&jb, "name", hostname);
    tr_jb_kv_str(&jb, "deviceType", host->device_type ? host->device_type : "desktop");
    tr_jb_kv_str(&jb, "language", "en");
    tr_jb_kv_bool(&jb, "viewing", viewing);
    if (!is_direct_req) {
        tr_lan_iface_t lans[16];
        size_t lan_n = tr_wol_active_lan_interfaces(lans, 16);
        tr_jb_kv_arr_begin(&jb, "lan");
        for (size_t i = 0; i < lan_n; ++i) {
            tr_jb_obj_begin(&jb);
            tr_jb_kv_str(&jb, "mac", lans[i].mac);
            tr_jb_kv_str(&jb, "ip", lans[i].ip);
            tr_jb_kv_str(&jb, "broadcast", lans[i].broadcast);
            tr_jb_kv_str(&jb, "subnet", lans[i].subnet);
            tr_jb_obj_end(&jb);
        }
        tr_jb_arr_end(&jb);
    }
    tr_jb_obj_end(&jb);
    size_t jlen = 0;
    char *json = tr_jb_take(&jb, &jlen);
    tailhttp_send_json(conn, 200, json, jlen, NULL);
    free(json);
}

void tr_host_handle_wake(tr_host_t *host, tailhttp_conn_t *conn,
                         const tailhttp_req_t *req, bool is_direct_req, bool local) {
    if (is_direct_req || !local) {
        tailhttp_send_error(conn, 403, "Local access required.", NULL, false);
        return;
    }
    tr_jv_t *body = tr_json_parse(req->body ? req->body : "", req->body_len);
    if (!body || !tr_jv_is_obj(body)) {
        tr_json_free(body);
        tailhttp_send_error(conn, 400, "Invalid JSON body.", NULL, false);
        return;
    }
    const char *raw_mac = tr_jv_str(tr_jv_get(body, "mac"), NULL);
    const char *raw_bcast = tr_jv_str(tr_jv_get(body, "broadcast"), NULL);
    char mac_in[32] = {0};
    char bcast_in[16] = {0};
    if (raw_mac && raw_mac[0]) snprintf(mac_in, sizeof(mac_in), "%s", raw_mac);
    if (raw_bcast && raw_bcast[0]) snprintf(bcast_in, sizeof(bcast_in), "%s", raw_bcast);
    tr_json_free(body);

    char norm_mac[18];
    if (!tr_wol_normalize_mac(mac_in, norm_mac)) {
        tailhttp_send_error(conn, 400, "Invalid MAC address. Expected XX:XX:XX:XX:XX:XX.",
                            NULL, false);
        return;
    }

    char hostname[128] = {0};
    pthread_mutex_lock(&host->mu);
    snprintf(hostname, sizeof(hostname), "%s", host->hostname);
    pthread_mutex_unlock(&host->mu);

    tr_lan_iface_t lans[16];
    size_t lan_n = tr_wol_active_lan_interfaces(lans, 16);
    char err[192] = {0};
    int status = 500;
    if (tr_wol_send_magic_packet(norm_mac, bcast_in[0] ? bcast_in : NULL,
                                 lans, lan_n, err, sizeof(err), &status) != 0) {
        tailhttp_send_error(conn, status,
                            err[0] ? err : "Could not send Wake-on-LAN packet.",
                            NULL, false);
        return;
    }

    tr_jb_t jb;
    tr_jb_init(&jb, 192);
    tr_jb_obj_begin(&jb);
    tr_jb_kv_bool(&jb, "ok", true);
    tr_jb_kv_str(&jb, "mac", norm_mac);
    tr_jb_kv_str(&jb, "via", hostname);
    tr_jb_kv_bool(&jb, "relayed", false);
    tr_jb_obj_end(&jb);
    size_t jlen = 0;
    char *json = tr_jb_take(&jb, &jlen);
    tailhttp_send_json(conn, 200, json, jlen, NULL);
    free(json);
}
