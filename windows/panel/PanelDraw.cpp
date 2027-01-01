#include "PanelState.h"

namespace panel_ui {

static void drawControl(int id) {
    const auto &control = controls[id];
    if (!control.visible) return;
    const RECT r = control.rect;
    if (control.scrollable && (r.bottom <= px(kHeaderH) || r.top >= px(height - kFooterH))) return;
    auto *rt = theme.panelRT.Get();
    rt->SetTransform(D2D1::Matrix3x2F::Translation(float(r.left), float(r.top)));
    const int bw = r.right - r.left, bh = r.bottom - r.top;
    bool enabled = control.enabled;
    bool hot = (hovered == id) && enabled;
    bool pressed = (pressedControl == id) && hot;

    if (id == SectionLabel || id == DirectTitle || id == DirectSubtitle || id == NoInterface) {
        IDWriteTextFormat *fmt = id == DirectTitle                    ? fmtHost.Get()
                                 : id == SectionLabel                ? fmtMedium.Get()
                                 : id == DirectSubtitle || id == NoInterface ? fmtSmall.Get()
                                                                      : fmtRegular.Get();
        const bool isErrHint = id == DirectSubtitle && !model.directError.empty();
        COLORREF col = id == DirectTitle ? ink : isErrHint ? warnOrange : muted;
        drawText(controls[id].text, fmt, 0.0f, 0.0f, float(bw), float(bh), col,
                 DWRITE_TEXT_ALIGNMENT_LEADING);
    } else if (id == DirToggle) {
        drawToggleSwitch(0.0f, 0.0f, float(bw), float(bh), toggleAnim, hot, enabled);
    } else if (id == DirPortPill) {
        auto text = controls[DirPortPill].text;
        auto *tf = fmtMono ? fmtMono.Get() : fmtSmall.Get();
        float tw = measureTextWidth(text, tf);
        float pillW = std::min(float(bw), tw + pxf(14.0f));
        float pillH = float(bh) - pxf(1.0f);
        COLORREF fill = pressed ? tint : hot ? btnHover : segTrack;
        fillRoundRect(0.0f, pxf(0.5f), pillW, pillH, pillH * 0.5f, fill, line, hot ? 0.9f : 0.0f, 1.0f);
        drawText(text, tf, 0.0f, 0.0f, pillW, float(bh), hot ? ink : muted, DWRITE_TEXT_ALIGNMENT_CENTER);
    } else if (id == DirAddrCombo) {
        COLORREF fill = !enabled ? bg : pressed ? tint : hot ? btnHover : (darkMode ? RGB(42, 46, 54) : card);
        COLORREF edge = !enabled ? line : hot ? muted : line;
        fillRoundRect(0.0f, 0.0f, float(bw), float(bh), pxf(8.0f), fill, edge, 1.0f, 1.0f);
        drawText(controls[DirAddrCombo].text, fmtRegular.Get(), pxf(10.0f), 0.0f, float(bw) - pxf(28.0f), float(bh),
                 enabled ? ink : muted);
        // Subtle downward chevron on right
        auto br = makeBrush(muted);
        auto st = roundStroke();
        float sw = std::max(1.25f, pxf(1.35f));
        float cx = float(bw) - pxf(14.0f), cy = float(bh) * 0.5f;
        rt->DrawLine(D2D1::Point2F(cx - pxf(3.4f), cy - pxf(1.6f)), D2D1::Point2F(cx, cy + pxf(2.0f)), br.Get(),
                        sw, st.Get());
        rt->DrawLine(D2D1::Point2F(cx, cy + pxf(2.0f)), D2D1::Point2F(cx + pxf(3.4f), cy - pxf(1.6f)), br.Get(),
                        sw, st.Get());
    } else if (id == DirCopyAiBtn) {
        const bool isCopied = dirAiCopied;
        COLORREF fill = isCopied ? goodPill
                        : pressed ? tint
                        : hot     ? btnHover
                                  : card;
        COLORREF edge = isCopied ? good : (hot ? muted : line);
        fillRoundRect(0.0f, 0.0f, float(bw), float(bh), pxf(8.0f), fill, edge, 1.0f, 1.0f);
        auto name = controls[id].text;
        float tw = measureTextWidth(name, fmtSemiBold.Get());
        COLORREF fg = isCopied ? goodText : ink;
        if (isCopied) {
            float gap = pxf(6.0f), iconW = pxf(10.0f);
            float totalW = iconW + gap + tw;
            float startX = std::max(pxf(10.0f), (float(bw) - totalW) * 0.5f);
            drawCheckIcon(startX + iconW * 0.5f, float(bh) * 0.5f, fg);
            drawText(name, fmtSemiBold.Get(), startX + iconW + gap, 0.0f, tw + pxf(2.0f), float(bh), fg);
        } else {
            drawText(name, fmtSemiBold.Get(), pxf(8.0f), 0.0f, float(bw) - pxf(16.0f), float(bh), fg,
                     DWRITE_TEXT_ALIGNMENT_CENTER);
        }
    } else if (id == DirResetBtn) {
        COLORREF fill = !enabled ? bg : pressed ? tint : hot ? btnHover : card;
        COLORREF edge = !enabled ? line : hot ? muted : line;
        fillRoundRect(0.0f, 0.0f, float(bw), float(bh), pxf(8.0f), fill, edge, 1.0f, 1.0f);
        drawRotateIcon(float(bw) * 0.5f, float(bh) * 0.5f, enabled ? ink : muted);
    } else if (id == DirSettingsBtn) {
        COLORREF fill = !enabled ? bg : pressed ? tint : hot ? btnHover : card;
        COLORREF edge = !enabled ? line : hot ? muted : line;
        fillRoundRect(0.0f, 0.0f, float(bw), float(bh), pxf(8.0f), fill, edge, 1.0f, 1.0f);
        drawGearIcon(float(bw) * 0.5f, float(bh) * 0.5f, pxf(8.0f), enabled ? ink : muted);
    } else if (id == StatusLabel) {
        auto text = controls[StatusLabel].text;
        float tw = measureTextWidth(text, fmtSemiBold.Get());
        float pillW = std::min(float(bw), tw + pxf(34.0f));
        float pillL = 0.0f;
        float pillT = pxf(1.0f), pillH = float(bh) - pxf(2.0f);
        bool ok = model.directEnabled && model.directError.empty() && model.displays > 0;
        COLORREF dotCol = ok ? good : muted;
        COLORREF pillBg = highContrast ? bg : ok ? goodPill : tint;
        COLORREF pillFg = highContrast ? ink : ok ? goodText : muted;
        fillRoundRect(pillL, pillT, pillW, pillH, pillH * 0.5f, pillBg, ink, highContrast ? 1.0f : 0.0f,
                      highContrast ? 1.0f : 0.0f);
        float dotR = pxf(3.2f);
        auto dotBr = makeBrush(dotCol);
        rt->FillEllipse(D2D1::Ellipse(D2D1::Point2F(pillL + pxf(13.5f), float(bh) * 0.5f), dotR, dotR),
                           dotBr.Get());
        drawText(text, fmtSemiBold.Get(), pillL + pxf(22.0f), 0.0f, pillW - pxf(28.0f), float(bh), pillFg);
    } else if (id == WinMinBtn || id == WinCloseBtn) {
        bool isClose = (id == WinCloseBtn);
        if (hot || pressed) {
            COLORREF fill = isClose ? (pressed ? RGB(196, 43, 40) : RGB(224, 62, 58))
                                    : (pressed ? tint : btnHover);
            fillRoundRect(pxf(1.0f), pxf(1.0f), float(bw) - pxf(2.0f), float(bh) - pxf(2.0f), pxf(6.0f), fill, fill,
                          0.0f, 0.0f);
        }
        COLORREF glyphCol = (isClose && (hot || pressed)) ? RGB(255, 255, 255) : (hot ? ink : muted);
        auto br = makeBrush(glyphCol);
        auto st = roundStroke();
        float sw = std::max(1.2f, pxf(1.25f));
        float cx = float(bw) * 0.5f, cy = float(bh) * 0.5f;
        if (isClose) {
            float r = pxf(4.4f);
            rt->DrawLine(D2D1::Point2F(cx - r, cy - r), D2D1::Point2F(cx + r, cy + r), br.Get(), sw, st.Get());
            rt->DrawLine(D2D1::Point2F(cx + r, cy - r), D2D1::Point2F(cx - r, cy + r), br.Get(), sw, st.Get());
        } else {
            float r = pxf(4.8f);
            rt->DrawLine(D2D1::Point2F(cx - r, cy), D2D1::Point2F(cx + r, cy), br.Get(), sw, st.Get());
        }
    } else if (id == FooterVersion) {
        const bool isInFlight = dialogs.updateApplyBusy || model.updateState == "downloading" ||
                                model.updateState == "verifying" || model.updateState == "installing";
        const bool hasAvailable = !isInFlight && (model.updateState == "available" || model.updateState == "error");
        if (isInFlight) {
            bool det = (model.updateState == "downloading");
            drawUpdateProgressRing(float(bw) * 0.5f, float(bh) * 0.5f, pxf(7.0f), det,
                                   static_cast<float>(model.updateProgress), dialogs.updateSpinAngle,
                                   muted, accent);
        } else if (hasAvailable) {
            if (hot || pressed) {
                auto hbr = makeBrush(accent, pressed ? 0.20f : 0.12f);
                rt->FillRoundedRectangle(
                    D2D1::RoundedRect(D2D1::RectF(0.0f, pxf(1.0f), float(bw), float(bh) - pxf(1.0f)), pxf(6.0f), pxf(6.0f)),
                    hbr.Get());
            }
            COLORREF circleCol = (model.updateState == "error") ? warnOrange : accent;
            drawUpdateArrowCircle(float(bw) * 0.5f, float(bh) * 0.5f, pxf(8.0f), circleCol, accentText);
        } else {
            if (hot || pressed) {
                fillRoundRect(0.0f, pxf(1.0f), float(bw), float(bh) - pxf(2.0f), pxf(6.0f), pressed ? tint : btnHover,
                              line, 0.0f, 0.0f);
            }
            auto *tf = fmtMono ? fmtMono.Get() : fmtSmall.Get();
            drawText(controls[FooterVersion].text, tf, pxf(6.0f), 0.0f, float(bw) - pxf(12.0f), float(bh), hot ? ink : muted);
        }
    } else if (id == Login || id == RemoteUnlock) {
        bool checked = id == Login ? model.login : model.remoteUnlock;
        float cbSize = pxf(15.0f);
        float cbY = (float(bh) - cbSize) * 0.5f;
        drawCheckbox(pxf(2.0f), cbY, cbSize, checked, hot, enabled);
        drawText(controls[id].text, fmtRegular.Get(), cbSize + pxf(8.0f), 0.0f,
                 float(bw) - cbSize - pxf(8.0f), float(bh), enabled ? muted : line);
    } else {
        bool primary = (id == DirCopyBtn);
        const QrCode *qrToDraw = (id == DirQrBtn && directQr) ? &*directQr : nullptr;
        if (qrToDraw) {
            int n = qrToDraw->getSize();
            if (n > 0) {
                if (darkMode) {
                    fillRoundRect(0.0f, 0.0f, float(bw), float(bh), pxf(8.0f), RGB(255, 255, 255),
                                  RGB(255, 255, 255), 0.0f, 0.0f);
                }
                const float inset = darkMode ? pxf(4.0f) : 0.0f;
                const float avail = std::max(1.0f, float(std::min<int>(bw, bh)) - inset * 2.0f);
                const float mod = avail / float(n);
                const float qx = (float(bw) - avail) * 0.5f;
                const float qy = (float(bh) - avail) * 0.5f;
                const float blankCorner = 2.5f * mod;
                const float blankLeft = qx + avail - blankCorner;
                const float blankTop = qy + avail - blankCorner;
                auto blk = makeBrush(RGB(18, 20, 24));
                const bool customFinders = (n >= 21);
                auto isFinder = [n](int x, int y) {
                    return (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7);
                };
                ComPtr<ID2D1RoundedRectangleGeometry> clipGeom;
                ComPtr<ID2D1Layer> clipLayer;
                bool pushedClip = false;
                if (theme.d2dFactory &&
                    SUCCEEDED(theme.d2dFactory->CreateRoundedRectangleGeometry(
                        D2D1::RoundedRect(D2D1::RectF(qx, qy, qx + avail, qy + avail), 2.5f * mod, 2.5f * mod),
                        &clipGeom)) &&
                    SUCCEEDED(rt->CreateLayer(nullptr, &clipLayer))) {
                    rt->PushLayer(D2D1::LayerParameters(D2D1::RectF(qx, qy, qx + avail, qy + avail), clipGeom.Get()),
                                  clipLayer.Get());
                    pushedClip = true;
                }
                rt->SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
                const float pad = 0.2f;
                for (int j = 0; j < n; ++j)
                    for (int i = 0; i < n; ++i) {
                        if (customFinders && isFinder(i, j))
                            continue;
                        if (qrToDraw->getModule(i, j)) {
                            const float ml = qx + float(i) * mod - pad;
                            const float mt = qy + float(j) * mod - pad;
                            const float mr = qx + float(i + 1) * mod + pad;
                            const float mb = qy + float(j + 1) * mod + pad;
                            if (mr > blankLeft && mb > blankTop)
                                continue;
                            rt->FillRectangle(
                                D2D1::RectF(ml, mt, mr, mb),
                                blk.Get());
                        }
                    }
                if (customFinders && theme.d2dFactory) {
                    enum class OuterCorner { TopLeft, TopRight, BottomLeft };
                    auto makeOneCornerPath = [&](float l, float t, float r, float b, OuterCorner corner,
                                                 float rad) -> ComPtr<ID2D1PathGeometry> {
                        ComPtr<ID2D1PathGeometry> geom;
                        if (FAILED(theme.d2dFactory->CreatePathGeometry(&geom)))
                            return nullptr;
                        ComPtr<ID2D1GeometrySink> sink;
                        if (FAILED(geom->Open(&sink)))
                            return nullptr;
                        D2D1_SIZE_F arcSize = D2D1::SizeF(rad, rad);
                        if (corner == OuterCorner::TopLeft) {
                            sink->BeginFigure(D2D1::Point2F(l + rad, t), D2D1_FIGURE_BEGIN_FILLED);
                            sink->AddLine(D2D1::Point2F(r, t));
                            sink->AddLine(D2D1::Point2F(r, b));
                            sink->AddLine(D2D1::Point2F(l, b));
                            sink->AddLine(D2D1::Point2F(l, t + rad));
                            sink->AddArc(D2D1::ArcSegment(D2D1::Point2F(l + rad, t), arcSize, 0.0f,
                                                          D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
                        } else if (corner == OuterCorner::TopRight) {
                            sink->BeginFigure(D2D1::Point2F(l, t), D2D1_FIGURE_BEGIN_FILLED);
                            sink->AddLine(D2D1::Point2F(r - rad, t));
                            sink->AddArc(D2D1::ArcSegment(D2D1::Point2F(r, t + rad), arcSize, 0.0f,
                                                          D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
                            sink->AddLine(D2D1::Point2F(r, b));
                            sink->AddLine(D2D1::Point2F(l, b));
                        } else {
                            sink->BeginFigure(D2D1::Point2F(l, t), D2D1_FIGURE_BEGIN_FILLED);
                            sink->AddLine(D2D1::Point2F(r, t));
                            sink->AddLine(D2D1::Point2F(r, b));
                            sink->AddLine(D2D1::Point2F(l + rad, b));
                            sink->AddArc(D2D1::ArcSegment(D2D1::Point2F(l, b - rad), arcSize, 0.0f,
                                                          D2D1_SWEEP_DIRECTION_CLOCKWISE, D2D1_ARC_SIZE_SMALL));
                        }
                        sink->EndFigure(D2D1_FIGURE_END_CLOSED);
                        sink->Close();
                        return geom;
                    };
                    ComPtr<ID2D1StrokeStyle> miterStyle;
                    theme.d2dFactory->CreateStrokeStyle(
                        D2D1::StrokeStyleProperties(D2D1_CAP_STYLE_FLAT, D2D1_CAP_STYLE_FLAT, D2D1_CAP_STYLE_FLAT,
                                                    D2D1_LINE_JOIN_MITER, 10.0f),
                        nullptr, 0, &miterStyle);
                    struct FinderSpec {
                        int fx, fy;
                        OuterCorner corner;
                    };
                    const FinderSpec finders[3] = {
                        {0, 0, OuterCorner::TopLeft},
                        {n - 7, 0, OuterCorner::TopRight},
                        {0, n - 7, OuterCorner::BottomLeft},
                    };
                    for (const auto &f : finders) {
                        const float bx = qx + float(f.fx) * mod;
                        const float by = qy + float(f.fy) * mod;
                        if (auto ring = makeOneCornerPath(bx + 0.5f * mod, by + 0.5f * mod, bx + 6.5f * mod,
                                                          by + 6.5f * mod, f.corner, 2.0f * mod)) {
                            rt->DrawGeometry(ring.Get(), blk.Get(), mod, miterStyle.Get());
                        }
                        if (auto core = makeOneCornerPath(bx + 2.0f * mod, by + 2.0f * mod, bx + 5.0f * mod,
                                                          by + 5.0f * mod, f.corner, 1.0f * mod)) {
                            rt->FillGeometry(core.Get(), blk.Get());
                        }
                    }
                }
                if (pushedClip) {
                    rt->PopLayer();
                }
            }
        } else {
            auto name = controls[id].text;
            bool copied = id == DirCopyBtn && directCopied;
            COLORREF fg = !enabled ? muted : primary ? accentText : ink;
            if (primary && enabled) {
                ensureShadows();
                drawNineSliceShadow(copied ? greenGlowBmp.Get() : btnGlowBmp.Get(), 0.0f, 0.0f, float(bw), float(bh),
                                    px(9), std::max(3, px(5)), pxf(1.5f));
                COLORREF topC = copied   ? RGB(36, 162, 76)
                              : pressed  ? RGB(32, 96, 212)
                              : hot      ? RGB(48, 120, 242)
                                         : RGB(45, 117, 240);
                COLORREF botC = copied   ? RGB(54, 188, 96)
                              : pressed  ? RGB(40, 106, 224)
                              : hot      ? RGB(66, 138, 252)
                                         : RGB(58, 130, 246);
                fillGradientButton(0.0f, 0.0f, float(bw), float(bh), pxf(9.0f), topC, botC, pressed ? 0.08f : 0.16f);
            } else {
                COLORREF fill = !enabled ? bg : pressed ? tint : hot ? btnHover : card;
                COLORREF edge = !enabled ? line : hot ? muted : line;
                fillRoundRect(0.0f, 0.0f, float(bw), float(bh), pxf(9.0f), fill, edge, 1.0f, 1.0f);
            }
            if (primary) {
                float tw = measureTextWidth(name, fmtSemiBold.Get());
                float iconW = pxf(14.0f), gap = pxf(6.0f);
                float totalW = iconW + gap + tw;
                float startX = std::max(pxf(10.0f), (float(bw) - totalW) * 0.5f);
                if (copied)
                    drawCheckIcon(startX + iconW * 0.5f, float(bh) * 0.5f, fg);
                else
                    drawLinkIcon(startX + iconW * 0.5f, float(bh) * 0.5f, fg);
                drawText(name, fmtSemiBold.Get(), startX + iconW + gap, 0.0f, float(bw) - (startX + iconW + gap) - pxf(6.0f),
                         float(bh), fg);
            } else {
                drawText(name, fmtSemiBold.Get(), 0.0f, 0.0f, float(bw), float(bh), fg,
                         DWRITE_TEXT_ALIGNMENT_CENTER);
            }
        }
    }

    if (keyboardFocus && id == focused && GetFocus() == window) {
        auto brush = makeBrush(accent);
        rt->DrawRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(1, 1, float(bw)-1, float(bh)-1), px(5), px(5)),
                                 brush.Get(), pxf(2));
    }
}

void discardPanelTarget() {
    cardShadowBmp.Reset();
    btnGlowBmp.Reset();
    greenGlowBmp.Reset();
    compactGlowBmp.Reset();
    theme.panelRT.Reset();
    if (theme.panelDC) {
        if (theme.panelOldBitmap)
            SelectObject(theme.panelDC, theme.panelOldBitmap);
        if (theme.panelBitmap)
            DeleteObject(theme.panelBitmap);
        DeleteDC(theme.panelDC);
    }
    theme.panelDC = nullptr;
    theme.panelBitmap = nullptr;
    theme.panelOldBitmap = nullptr;
    theme.panelSize = {};
}

static bool preparePanelBuffer(HDC dc, const RECT &client) {
    if (client.right <= 0 || client.bottom <= 0 || !theme.d2dFactory)
        return false;
    if (theme.panelRT && theme.panelSize.cx == client.right && theme.panelSize.cy == client.bottom)
        return true;
    if (!theme.panelDC)
        theme.panelDC = CreateCompatibleDC(dc);
    if (!theme.panelDC)
        return false;
    if (theme.panelSize.cx != client.right || theme.panelSize.cy != client.bottom) {
        BITMAPINFO info{};
        info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        info.bmiHeader.biWidth = client.right;
        info.bmiHeader.biHeight = -client.bottom;
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        info.bmiHeader.biCompression = BI_RGB;
        void *bits = nullptr;
        HBITMAP bitmap = CreateDIBSection(dc, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
        if (!bitmap)
            return false;
        auto old = SelectObject(theme.panelDC, bitmap);
        if (!old || old == HGDI_ERROR) {
            DeleteObject(bitmap);
            return false;
        }
        if (theme.panelBitmap)
            DeleteObject(theme.panelBitmap);
        else
            theme.panelOldBitmap = old;
        theme.panelBitmap = bitmap;
        theme.panelSize = {client.right, client.bottom};
    }
    if (!theme.panelRT) {
        auto props = D2D1::RenderTargetProperties(
            D2D1_RENDER_TARGET_TYPE_DEFAULT,
            D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_IGNORE), 96, 96);
        if (FAILED(theme.d2dFactory->CreateDCRenderTarget(&props, &theme.panelRT)))
            return false;
        theme.drawingPanel = true;
        applyTextRenderingParams();
        theme.drawingPanel = false;
    }
    if (FAILED(theme.panelRT->BindDC(theme.panelDC, &client))) {
        discardPanelTarget();
        return false;
    }
    return true;
}

void paint() {
    PAINTSTRUCT ps{};
    HDC dc = BeginPaint(window, &ps);
    RECT client{};
    GetClientRect(window, &client);
    if (preparePanelBuffer(dc, client)) {
        auto *rt = theme.panelRT.Get();
        theme.drawingPanel = true;
        rt->BeginDraw();
        rt->SetTransform(D2D1::Matrix3x2F::Identity());
        rt->Clear(d2dColor(bg));
        float topY = float(px(kHeaderH)), botY = float(px(height - kFooterH));
        rt->PushAxisAlignedClip(D2D1::RectF(0, topY, float(client.right), botY), D2D1_ANTIALIAS_MODE_ALIASED);
        rt->SetTransform(D2D1::Matrix3x2F::Translation(0, float(-scrollY)));
        ensureShadows();

        // Share This PC card with smooth animated height & Gaussian soft shadow
        float cardTopF = 82.0f;
        float cardH = currentCardH;
        float borderAlpha = highContrast ? 1.0f : darkMode ? 0.72f : 1.0f;
        drawNineSliceShadow(cardShadowBmp.Get(), pxf(20.0f), pxf(cardTopF), pxf(float(width - 40)), pxf(cardH),
                            px(14), std::max(4, px(7)), pxf(2.0f));
        fillRoundRect(pxf(20.0f), pxf(cardTopF), pxf(float(width - 40)), pxf(cardH), pxf(14.0f), card, line,
                      borderAlpha);
        if (model.directEnabled && cardH >= 120.0f) {
            auto divBr = makeBrush(dividerLine);
            const float divY = cardTopF + (model.directError.empty() ? 61.0f : 103.0f);
            rt->DrawLine(D2D1::Point2F(pxf(36.0f), pxf(divY)),
                            D2D1::Point2F(pxf(float(width - 36)), pxf(divY)), divBr.Get(), 1.0f);
        }

        drawControl(SectionLabel);
        rt->SetTransform(D2D1::Matrix3x2F::Identity());
        rt->PushAxisAlignedClip(D2D1::RectF(0, float(px(82)-scrollY), float(client.right),
                                            pxf(82 + cardH)-scrollY), D2D1_ANTIALIAS_MODE_ALIASED);
        for (int id : {DirectTitle, DirToggle,
                       DirectSubtitle, DirCopyAiBtn, DirPortPill, DirAddrCombo, NoInterface, DirCopyBtn, DirResetBtn,
                       DirSettingsBtn, DirQrBtn})
            drawControl(id);
        rt->PopAxisAlignedClip();
        rt->SetTransform(D2D1::Matrix3x2F::Identity());
        // Thin Direct2D overlay pill scrollbar on right edge when middle content overflows
        int maxSc = maxContentScroll();
        if (maxSc > 0) {
            float viewH = botY - topY;
            float totalH = pxf(float(totalContentHeight()));
            float trackPad = pxf(6.0f);
            float trackH = std::max(pxf(18.0f), viewH - trackPad * 2.0f);
            float thumbH = std::max(pxf(26.0f), trackH * (viewH / totalH));
            float thumbTop = topY + trackPad + (float(scrollY) / float(maxSc)) * (trackH - thumbH);
            float barW = pxf(4.5f);
            float barX = pxf(float(width)) - pxf(9.0f);
            auto sbr = makeBrush(muted, 0.36f);
            rt->FillRoundedRectangle(
                D2D1::RoundedRect(D2D1::RectF(barX, thumbTop, barX + barW, thumbTop + thumbH), barW * 0.5f, barW * 0.5f),
                sbr.Get());
        }
        rt->PopAxisAlignedClip();

        // Fixed footer divider
        {
            auto dbr = makeBrush(line);
            float fy = botY + 0.5f;
            rt->DrawLine(D2D1::Point2F(0.0f, fy), D2D1::Point2F(pxf(float(width)), fy), dbr.Get(), 1.0f);
        }

        for (int id : {StatusLabel, WinMinBtn, WinCloseBtn, FooterVersion, RemoteUnlock, Login})
            drawControl(id);
        const HRESULT endHr = rt->EndDraw();
        if (SUCCEEDED(endHr)) {
            BitBlt(dc, 0, 0, client.right, client.bottom, theme.panelDC, 0, 0, SRCCOPY);
        } else if (endHr == D2DERR_RECREATE_TARGET) {
            discardPanelTarget();
            InvalidateRect(window, nullptr, FALSE);
        }
    }
    theme.drawingPanel = false;
    EndPaint(window, &ps);
}

} // namespace panel_ui
