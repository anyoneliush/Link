#include "tr_panel_view.h"

#include <math.h>
#include <stdio.h>
#include <string.h>

void tr_panel_render(const tr_gfx_t *g, cairo_t *cr, double scale_x, double scale_y,
                     tr_layout_t *l, const tr_palette_t *pal,
                     const tr_panel_state_t *st, double scroll_y,
                     tr_hit_t hovered, tr_hit_t pressed, tr_hit_t focused,
                     int64_t now_ms, int64_t now_epoch) {
    (void)now_epoch;
    const tr_text_style_t f_section = { "Inter, Sans", 12.0, TR_PANGO_WEIGHT_SEMIBOLD, TR_PANGO_ALIGN_LEFT, TR_PANGO_ELLIPSIZE_END };
    const tr_text_style_t f_host    = { "Inter, Sans", 15.0, TR_PANGO_WEIGHT_SEMIBOLD, TR_PANGO_ALIGN_LEFT, TR_PANGO_ELLIPSIZE_END };
    const tr_text_style_t f_hint    = { "Inter, Sans", 12.0, TR_PANGO_WEIGHT_NORMAL, TR_PANGO_ALIGN_LEFT, TR_PANGO_ELLIPSIZE_END };
    const tr_text_style_t f_mono    = { "JetBrains Mono, Monospace", 11.5, TR_PANGO_WEIGHT_MEDIUM, TR_PANGO_ALIGN_LEFT, TR_PANGO_ELLIPSIZE_MIDDLE };
    const tr_text_style_t f_port    = { "JetBrains Mono, Monospace", 10.5, TR_PANGO_WEIGHT_MEDIUM, TR_PANGO_ALIGN_CENTER, TR_PANGO_ELLIPSIZE_END };
    const tr_text_style_t f_btn     = { "Inter, Sans", 12.5, TR_PANGO_WEIGHT_SEMIBOLD, TR_PANGO_ALIGN_LEFT, TR_PANGO_ELLIPSIZE_END };
    const tr_text_style_t f_pill    = { "Inter, Sans", 11.5, TR_PANGO_WEIGHT_SEMIBOLD, TR_PANGO_ALIGN_LEFT, TR_PANGO_ELLIPSIZE_END };
    const tr_text_style_t f_ver     = { "JetBrains Mono, Monospace", 11.0, TR_PANGO_WEIGHT_MEDIUM, TR_PANGO_ALIGN_LEFT, TR_PANGO_ELLIPSIZE_END };
    const tr_text_style_t f_footer  = { "Inter, Sans", 12.0, TR_PANGO_WEIGHT_NORMAL, TR_PANGO_ALIGN_LEFT, TR_PANGO_ELLIPSIZE_END };

    g->save(cr);
    g->scale(cr, scale_x, scale_y);

    int shadow_pad = st ? st->shadow_pad : 0;
    if (shadow_pad > 0) {
        tr_panel_draw_window_shadow(g, cr, (double)shadow_pad, (double)shadow_pad,
                                    (double)l->width, (double)l->height,
                                    (double)TR_CARD_RADIUS, pal);
        g->translate(cr, (double)shadow_pad, (double)shadow_pad);
        g->save(cr);
        tr_panel_path_rounded_rect(g, cr, 0.0, 0.0, (double)l->width, (double)l->height,
                                   (double)TR_CARD_RADIUS);
        g->clip(cr);
    }

    /* 1. Window background */
    tr_panel_set_color(g, cr, pal->bg);
    g->rectangle(cr, 0, 0, (double)l->width, (double)l->height);
    g->fill(cr);

    /* 2. Header bar: status pill on the left, close button on the right */
    bool online = st->direct_enabled;
    bool has_display = (st->host_running || st->display_count > 0);
    bool is_ready = online && has_display;

    char status_txt[48];
    if (!online) {
        snprintf(status_txt, sizeof(status_txt), "Offline");
    } else if (!has_display) {
        snprintf(status_txt, sizeof(status_txt), "No Display");
    } else if (st->active_sessions > 0) {
        snprintf(status_txt, sizeof(status_txt), "%d connected", st->active_sessions);
    } else {
        snprintf(status_txt, sizeof(status_txt), "Ready");
    }

    double st_tw = 0.0, st_th = 0.0;
    tr_panel_measure_text(g, cr, status_txt, &f_pill, 110.0, &st_tw, &st_th);
    double pill_w = st_tw + 28.0;
    if (pill_w < 68.0) pill_w = 68.0;
    double max_pill_w = l->content_w - 2.0 * (double)TR_OUTER_MARGIN - 44.0;
    if (pill_w > max_pill_w) pill_w = max_pill_w;
    double pill_h = 24.0;
    double pill_x = l->content_x + (double)TR_OUTER_MARGIN;
    double pill_y = l->content_y + 11.0;

    tr_rgba_t pill_bg = is_ready ? pal->emerald_bg : pal->warning_bg;
    tr_rgba_t pill_bd = is_ready ? pal->emerald_border : pal->warning_border;
    tr_rgba_t pill_fg = is_ready ? pal->emerald_fg : pal->warning;
    tr_rgba_t dot_col = is_ready ? pal->emerald : pal->warning;

    tr_panel_fill_stroke_rounded_rect(g, cr, pill_x, pill_y, pill_w, pill_h, pill_h * 0.5,
                                      pill_bg, pill_bd, 1.0);
    tr_panel_draw_circle_dot(g, cr, pill_x + 11.5, pill_y + pill_h * 0.5, 3.2, dot_col);
    tr_panel_draw_text_box(g, cr, status_txt, pill_x + 19.0, pill_y, pill_w - 24.0, pill_h,
                           &f_pill, pill_fg);

    /* Header right: Close button */
    if (!st->server_decorations && l->close_btn.w > 0.0) {
        bool close_hot = (hovered.kind == TR_HIT_CLOSE_BTN);
        bool close_prs = (pressed.kind == TR_HIT_CLOSE_BTN);
        if (close_hot || close_prs) {
            tr_panel_fill_stroke_rounded_rect(g, cr, l->close_btn.x, l->close_btn.y,
                                              l->close_btn.w, l->close_btn.h, 13.0,
                                              close_prs ? pal->press : pal->hover,
                                              tr_panel_rgba_make(0, 0, 0, 0), 0.0);
        }
        tr_panel_draw_icon_close(g, cr, l->close_btn.x + l->close_btn.w * 0.5,
                                 l->close_btn.y + l->close_btn.h * 0.5,
                                 (close_hot || close_prs) ? pal->fg : pal->fg_muted);
    }

    g->save(cr);
    g->rectangle(cr, l->body_viewport.x, l->body_viewport.y,
                 l->body_viewport.w, l->body_viewport.h);
    g->clip(cr);
    g->translate(cr, 0.0, -scroll_y);

    /* 3. Share section header */
    tr_panel_draw_text_box(g, cr, "Share This Device", l->content_x + (double)TR_OUTER_MARGIN + 2.0, l->share_title_y,
                           220.0, 20.0, &f_section, pal->fg_secondary);

    /* 4. Direct Network (LAN / VPN) Share Card */
    tr_panel_draw_card(g, cr, l->share_card, pal);
    double badge_x = l->share_card.x + (double)TR_CARD_PAD;
    double badge_y = l->share_card.y + (double)TR_CARD_PAD;
    tr_panel_fill_stroke_rounded_rect(g, cr, badge_x, badge_y, 40.0, 40.0, 10.0,
                                      st->direct_enabled ? pal->accent_bg : tr_panel_rgba_with_alpha(pal->fg, 0.06),
                                      tr_panel_rgba_make(0, 0, 0, 0), 0.0);
    tr_panel_draw_icon_network(g, cr, badge_x + 20.0, badge_y + 20.0,
                               st->direct_enabled ? pal->accent_icon : pal->fg_muted);

    double text_x = badge_x + 52.0;
    double title_tw = 0.0, title_th = 0.0;
    tr_panel_measure_text(g, cr, "Direct Network", &f_host, 180.0, &title_tw, &title_th);
    tr_panel_draw_text_box(g, cr, "Direct Network", text_x, l->share_card.y + 15.0,
                           title_tw + 4.0, 22.0, &f_host, pal->fg);

    {
        char port_txt[20];
        if (st->port_editing) {
            snprintf(port_txt, sizeof(port_txt), ":%s|", st->port_buf);
        } else {
            snprintf(port_txt, sizeof(port_txt), ":%u",
                     (unsigned)(st->direct_port ? st->direct_port : TR_DIRECT_DEFAULT_PORT));
        }
        double ptw = 0.0, pth = 0.0;
        tr_panel_measure_text(g, cr, port_txt, &f_port, 72.0, &ptw, &pth);
        double pw = ptw + 14.0;
        if (st->port_editing && pw < 62.0) pw = 62.0;
        double px = text_x + title_tw + 8.0;
        double py = l->share_card.y + 16.0;
        double max_pw = l->direct_toggle.x - px - 8.0;
        if (max_pw > 36.0 && pw > max_pw) pw = max_pw;
        l->direct_port_pill = (tr_rect_t){ px, py, pw, 20.0 };

        bool port_hot = (hovered.kind == TR_HIT_DIRECT_PORT);
        tr_rgba_t pbg = st->port_editing ? pal->bg
                      : port_hot         ? pal->hover
                                         : pal->seg_track;
        tr_rgba_t pbd = st->port_editing ? (st->port_err ? pal->warning : pal->accent)
                      : port_hot         ? pal->border_strong
                                         : pal->border;
        tr_rgba_t pfg = st->port_editing ? pal->fg
                      : port_hot         ? pal->fg
                                         : pal->fg_secondary;
        tr_panel_fill_stroke_rounded_rect(g, cr, px, py, pw, 20.0, 10.0,
                                          pbg, pbd, st->port_editing ? 1.5 : 1.0);
        tr_panel_draw_text_box(g, cr, port_txt, px, py, pw, 20.0, &f_port, pfg);
    }

    const char *dsub = st->direct_error[0] ? "Direct Network needs attention"
        : st->direct_enabled
        ? "Accessible on your local network or VPN"
        : "Share over LAN or VPN with Direct Network";
    double sub_w = l->direct_toggle.x - text_x - 12.0;
    tr_panel_draw_text_box(g, cr, dsub, text_x, l->share_card.y + 37.0,
                           sub_w, 18.0, &f_hint, st->direct_error[0] ? pal->warning : pal->fg_secondary);

    tr_panel_draw_toggle_switch(g, cr, l->direct_toggle, st->direct_enabled,
                                hovered.kind == TR_HIT_DIRECT_TOGGLE, pal);

    if (st->direct_enabled) {
        tr_panel_draw_hline(g, cr, l->share_card.x + (double)TR_CARD_PAD,
                            l->share_card.x + l->share_card.w - (double)TR_CARD_PAD,
                            l->share_card.y + 66.5, pal->divider);

        if (st->direct_addr_count > 0) {
            bool addr_hot = (st->direct_addr_count > 1 && hovered.kind == TR_HIT_DIRECT_ADDR);
            tr_panel_fill_stroke_rounded_rect(g, cr, l->direct_addr.x, l->direct_addr.y,
                                              l->direct_addr.w, l->direct_addr.h, 8.0,
                                              addr_hot ? pal->hover : tr_panel_rgba_with_alpha(pal->fg, 0.05),
                                              addr_hot ? pal->border_strong : pal->border, 1.0);
            const char *ip = st->direct_addrs[st->direct_addr_index];
            tr_panel_draw_text_box(g, cr, ip, l->direct_addr.x + 10.0, l->direct_addr.y,
                                   l->direct_addr.w - 28.0, l->direct_addr.h, &f_mono, pal->fg);
            if (st->direct_addr_count > 1) {
                tr_panel_draw_icon_chevron_down(g, cr, l->direct_addr.x + l->direct_addr.w - 13.0,
                                                l->direct_addr.y + l->direct_addr.h * 0.5, pal->fg_secondary);
            }
        } else {
            tr_panel_draw_text_box(g, cr, "No active network connection",
                                   l->direct_addr.x, l->direct_addr.y,
                                   l->direct_addr.w, l->direct_addr.h, &f_hint, pal->fg_muted);
        }

        bool has_durl = (st->direct_url[0] != '\0' && st->direct_error[0] == '\0');
        tr_hit_kind_t dhit = has_durl ? TR_HIT_DIRECT_COPY : TR_HIT_AI_FIX;
        tr_panel_draw_share_action_btn(g, cr, l->direct_copy, &f_btn, pal, has_durl,
                                       has_durl && (now_ms < st->direct_copied_until_ms),
                                       st->has_ai_cli, hovered.kind == dhit, pressed.kind == dhit);

        bool rot_hot = (hovered.kind == TR_HIT_DIRECT_ROTATE);
        bool rot_prs = (pressed.kind == TR_HIT_DIRECT_ROTATE);
        tr_panel_fill_stroke_rounded_rect(g, cr, l->direct_rotate.x, l->direct_rotate.y,
                                          l->direct_rotate.w, l->direct_rotate.h, 8.0,
                                          rot_prs ? pal->press : rot_hot ? pal->hover : tr_panel_rgba_with_alpha(pal->fg, 0.05),
                                          rot_hot ? pal->border_strong : pal->border, 1.0);
        tr_panel_draw_icon_refresh(g, cr, l->direct_rotate.x + l->direct_rotate.w * 0.5,
                                   l->direct_rotate.y + l->direct_rotate.h * 0.5,
                                   rot_hot ? pal->fg : pal->fg_secondary);

        if (st->direct_qr_valid) {
            tr_panel_draw_qr_badge(g, cr, l->direct_qr, st->direct_qr_buf, st->direct_qr_valid,
                                   hovered.kind == TR_HIT_DIRECT_QR, pal);
        }
    }

    g->restore(cr);
    g->restore(cr);

    tr_rect_t track, thumb;
    if (tr_panel_scrollbar(l, scroll_y, &track, &thumb)) {
        tr_panel_path_rounded_rect(g, cr, track.x, track.y, track.w, track.h, 1.75);
        tr_panel_set_color(g, cr, tr_panel_rgba_with_alpha(pal->fg, 0.06));
        g->fill(cr);
        tr_panel_path_rounded_rect(g, cr, thumb.x, thumb.y, thumb.w, thumb.h, 1.75);
        tr_panel_set_color(g, cr, tr_panel_rgba_with_alpha(pal->fg, 0.24));
        g->fill(cr);
    }

    /* 7. Refined Subtle Footer Bar: Left muted version | Right Launch at Login */
    tr_panel_draw_hline(g, cr, l->content_x + (double)TR_OUTER_MARGIN,
                        l->content_x + l->content_w - (double)TR_OUTER_MARGIN,
                        l->footer.y + 0.5, tr_panel_rgba_with_alpha(pal->fg, pal->is_light ? 0.08 : 0.06));

    {
        bool login_hot = (hovered.kind == TR_HIT_LAUNCH_LOGIN);
        double login_tw = 0.0, login_th = 0.0;
        tr_panel_measure_text(g, cr, "Launch at Login", &f_footer, 200.0, &login_tw, &login_th);
        double right_edge = l->content_x + l->content_w - (double)TR_OUTER_MARGIN;
        double label_x = right_edge - login_tw;
        l->launch_login_box.x = floor(label_x - 8.0 - l->launch_login_box.w);
        l->launch_login_hit.x = l->launch_login_box.x;
        l->launch_login_hit.w = right_edge - l->launch_login_hit.x;
        tr_panel_draw_checkbox(g, cr, l->launch_login_box, st->launch_at_login, login_hot, pal);
        tr_panel_draw_text_box(g, cr, "Launch at Login",
                               label_x, l->footer.y,
                               login_tw + 2.0, l->footer.h,
                               &f_footer, login_hot ? pal->fg : pal->fg_secondary);

        if (st->update_available && st->update_latest[0]) {
            bool upd_hot = (hovered.kind == TR_HIT_FOOTER_UPDATE);
            bool upd_prs = (pressed.kind == TR_HIT_FOOTER_UPDATE);
            char ulabel[72];
            snprintf(ulabel, sizeof(ulabel), "v%s", st->update_latest);
            double utw = 0.0, uth = 0.0;
            double max_uw = l->launch_login_box.x - (l->content_x + (double)TR_OUTER_MARGIN) - 12.0;
            if (max_uw < 64.0) max_uw = 64.0;
            tr_panel_measure_text(g, cr, ulabel, &f_pill, max_uw - 30.0, &utw, &uth);
            double up_w = utw + 30.0;
            if (up_w > max_uw) up_w = max_uw;
            double up_h = 24.0;
            double up_x = l->content_x + (double)TR_OUTER_MARGIN;
            double up_y = l->footer.y + ((double)TR_FOOTER_H - up_h) * 0.5;
            l->footer_version = (tr_rect_t){ up_x, up_y, up_w, up_h };

            double bg_a = upd_prs ? (pal->is_light ? 0.20 : 0.26)
                        : upd_hot ? (pal->is_light ? 0.14 : 0.20)
                                  : (pal->is_light ? 0.08 : 0.12);
            double bd_a = upd_hot || upd_prs ? 0.44 : 0.24;
            tr_panel_fill_stroke_rounded_rect(g, cr, up_x, up_y, up_w, up_h, up_h * 0.5,
                                              tr_panel_rgba_with_alpha(pal->accent, bg_a),
                                              tr_panel_rgba_with_alpha(pal->accent, bd_a), 1.0);
            tr_rgba_t badge_col = upd_prs ? pal->accent_press
                                : upd_hot ? pal->accent_hover
                                          : pal->accent;
            tr_panel_draw_icon_update_arrow(g, cr, up_x + 11.5, up_y + up_h * 0.5, 7.0,
                                            badge_col, pal->accent_fg);
            tr_panel_draw_text_box(g, cr, ulabel, up_x + 22.0, up_y, up_w - 28.0, up_h,
                                   &f_pill, pal->fg);
        } else {
            bool ver_hot = (hovered.kind == TR_HIT_FOOTER_VERSION);
            bool ver_prs = (pressed.kind == TR_HIT_FOOTER_VERSION);
            if (ver_hot || ver_prs) {
                tr_panel_fill_stroke_rounded_rect(g, cr, l->footer_version.x, l->footer_version.y,
                                                  l->footer_version.w, l->footer_version.h, 6.0,
                                                  ver_prs ? pal->press : pal->hover,
                                                  tr_panel_rgba_make(0, 0, 0, 0), 0.0);
            }
            char ver_str[72];
            snprintf(ver_str, sizeof(ver_str), "v%s", st->version[0] ? st->version : TAILREMOTE_VERSION);
            tr_panel_draw_text_box(g, cr, ver_str, l->content_x + (double)TR_OUTER_MARGIN, l->footer_version.y,
                                   l->footer_version.w, l->footer_version.h,
                                   &f_ver, ver_hot ? pal->fg_secondary : pal->fg_muted);
        }
    }

    /* 8. Subtle toast overlay if active */
    if (st->toast_text[0] && now_ms < st->toast_until_ms) {
        double tw = 0.0, th = 0.0;
        tr_panel_measure_text(g, cr, st->toast_text, &f_pill, 280.0, &tw, &th);
        double box_w = tw + 24.0;
        double box_h = 28.0;
        double box_x = l->content_x + (l->content_w - box_w) * 0.5;
        double box_y = l->footer.y - box_h - 10.0;
        tr_panel_fill_stroke_rounded_rect(g, cr, box_x, box_y, box_w, box_h, 14.0,
                                          pal->fg, tr_panel_rgba_make(0, 0, 0, 0), 0.0);
        tr_text_style_t f_toast = f_pill;
        f_toast.align = TR_PANGO_ALIGN_CENTER;
        tr_panel_draw_text_box(g, cr, st->toast_text, box_x, box_y, box_w, box_h, &f_toast, pal->bg);
    }

    /* 9. In-panel Update Available modal sheet */
    if (st->update_sheet_open) {
        tr_panel_draw_update_sheet(g, cr, l, pal, st, hovered, pressed);
    }

    if (focused.kind != TR_HIT_NONE) {
        tr_hit_t hit;
        tr_rect_t rect;
        bool body;
        for (int i = 0; tr_panel_focus_target(l, st, i, &hit, &rect, &body); ++i) {
            if (hit.kind != focused.kind) continue;
            g->save(cr);
            if (body) {
                g->rectangle(cr, l->body_viewport.x, l->body_viewport.y,
                             l->body_viewport.w, l->body_viewport.h);
                g->clip(cr);
                rect.y -= scroll_y;
            }
            tr_panel_path_rounded_rect(g, cr, rect.x - 2.0, rect.y - 2.0,
                                       rect.w + 4.0, rect.h + 4.0, 6.0);
            tr_panel_set_color(g, cr, pal->accent);
            g->set_line_width(cr, 2.0);
            g->stroke(cr);
            g->restore(cr);
            break;
        }
    }

    if (shadow_pad > 0) {
        g->restore(cr);
        tr_rgba_t frame_col = pal->is_light
                                  ? tr_panel_rgba_with_alpha(pal->fg, 0.13)
                                  : tr_panel_rgba_make(1.0, 1.0, 1.0, 0.12);
        tr_panel_path_rounded_rect(g, cr, 0.5, 0.5, (double)l->width - 1.0, (double)l->height - 1.0,
                                   (double)TR_CARD_RADIUS - 0.5);
        tr_panel_set_color(g, cr, frame_col);
        g->set_line_width(cr, 1.0);
        g->stroke(cr);
        if (!pal->is_light) {
            tr_panel_draw_top_specular(g, cr, 0.0, 0.0, (double)l->width, (double)l->height,
                                       (double)TR_CARD_RADIUS, tr_panel_rgba_make(1.0, 1.0, 1.0, 0.08));
        }
    } else {
        /* Crisp 1px outer frame hairline */
        tr_panel_set_color(g, cr, tr_panel_rgba_with_alpha(pal->fg, pal->is_light ? 0.14 : 0.12));
        g->set_line_width(cr, 1.0);
        g->rectangle(cr, 0.5, 0.5, (double)l->width - 1.0, (double)l->height - 1.0);
        g->stroke(cr);
    }

    g->restore(cr);
}
