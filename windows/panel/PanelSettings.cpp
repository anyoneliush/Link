#include "PanelState.h"
#include <windowsx.h>
#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <memory>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace panel_ui {
namespace {

constexpr wchar_t kSettingsClass[] = L"TailRemote.SettingsPopover";
constexpr wchar_t kSettingsTitle[] = L"Link Settings";
constexpr int kSettingsPortEditId = 401;
constexpr UINT kSettingsPortResultMsg = WM_APP + 41;

enum class SettingsHit {
    None,
    TabBasic,
    TabSystem,
    TabNetwork,
    PortField,
    PortApply,
    TokenRotate,
    RemoteUnlock,
    LaunchAtLogin,
};

struct SettingsLayout {
    int width = 0, height = 0;
    int bodyY = 0, bodyH = 0, notchH = 0, anchorX = 0;
    bool above = true;
    RECT tabBar{};
    RECT card{};
    RECT portField{}, applyBtn{}, tokenField{}, rotateBtn{};
    RECT remoteRow{}, remoteSwitch{}, launchRow{}, launchSwitch{};
    RECT networkHeader{}, networkEmpty{};
    int colX[4]{}, colW[4]{};
    std::vector<RECT> networkRows;
    int networkHeaderDividerY = 0;
    int networkRowStep = 0;
    RECT feedback{};
    int portLabelY = 0, dividerY = 0, tokenLabelY = 0;
};

struct SettingsState {
    HWND window = nullptr;
    HWND edit = nullptr;
    HFONT editFont = nullptr;
    HBRUSH fieldBrush = nullptr;
    COLORREF fieldBrushColor = CLR_INVALID;
    int tab = 0;
    bool shown = false;
    bool trackingMouse = false;
    SettingsLayout layout{};
    SettingsHit hover = SettingsHit::None;
    SettingsHit pressed = SettingsHit::None;
    std::wstring feedback;
    ULONGLONG autoClosedAt = 0;
    bool portApplyBusy = false;
};

SettingsState settingsUi;

COLORREF settingsSurfaceColor() {
    if (theme.highContrast) return theme.bg;
    return theme.darkMode ? RGB(48, 48, 52) : RGB(245, 245, 248);
}

COLORREF settingsCardColor() {
    if (theme.highContrast) return theme.card;
    return theme.darkMode ? RGB(59, 59, 64) : RGB(255, 255, 255);
}

COLORREF settingsFieldColor() {
    if (theme.highContrast) return theme.bg;
    return theme.darkMode ? RGB(46, 46, 50) : RGB(247, 248, 251);
}

COLORREF settingsTrackColor() {
    if (theme.highContrast) return theme.segTrack;
    return theme.darkMode ? RGB(67, 67, 72) : RGB(235, 237, 242);
}

COLORREF settingsSelectedColor() {
    if (theme.highContrast) return theme.segSelected;
    return theme.darkMode ? RGB(91, 91, 98) : RGB(255, 255, 255);
}

COLORREF settingsHoverColor() {
    if (theme.highContrast) return theme.btnHover;
    return theme.darkMode ? RGB(70, 70, 76) : RGB(246, 247, 250);
}

COLORREF settingsBorderColor() {
    if (theme.highContrast) return theme.line;
    return theme.darkMode ? RGB(102, 102, 111) : RGB(216, 219, 226);
}

COLORREF settingsDividerColor() {
    if (theme.highContrast) return theme.line;
    return theme.darkMode ? RGB(82, 82, 89) : RGB(223, 226, 232);
}

SettingsLayout buildSettingsLayout(bool above, int anchorX) {
    SettingsLayout L;
    L.notchH = px(8);
    L.width = px(360);
    L.bodyY = above ? 0 : L.notchH;
    const int pad = px(16);
    L.tabBar = RECT{pad, L.bodyY + pad, L.width - pad, L.bodyY + pad + px(28)};
    L.card.left = pad;
    L.card.right = L.width - pad;
    L.card.top = L.tabBar.bottom + px(12);
    const int cardTop = L.card.top;
    const int cardW = L.card.right - L.card.left;

    if (settingsUi.tab == 0) {
        const int innerX = L.card.left + px(12);
        L.portLabelY = cardTop + px(12);
        L.portField = RECT{innerX, L.portLabelY + px(16) + px(5), innerX + px(142),
                           L.portLabelY + px(16) + px(5) + px(28)};
        L.applyBtn = RECT{L.portField.right + px(8), L.portField.top,
                          L.portField.right + px(8) + px(60), L.portField.bottom};
        L.dividerY = L.portField.bottom + px(10);
        L.tokenLabelY = L.dividerY + px(1) + px(10);
        L.tokenField = RECT{innerX, L.tokenLabelY + px(16) + px(5), innerX + px(142),
                            L.tokenLabelY + px(16) + px(5) + px(28)};
        L.rotateBtn = RECT{L.tokenField.right + px(8), L.tokenField.top,
                           L.tokenField.right + px(8) + px(64), L.tokenField.bottom};
        L.card.bottom = L.tokenField.bottom + px(12);
    } else if (settingsUi.tab == 1) {
        const int innerX = L.card.left + px(12);
        const int rowW = cardW - px(24);
        L.remoteRow = RECT{innerX, cardTop + px(12), innerX + rowW, cardTop + px(12) + px(32)};
        L.launchRow = RECT{innerX, L.remoteRow.bottom + px(1), innerX + rowW,
                           L.remoteRow.bottom + px(1) + px(32)};
        const int switchW = px(32), switchH = px(18);
        const int switchRight = L.card.right - px(14);
        L.remoteSwitch = RECT{switchRight - switchW, L.remoteRow.top + (px(32) - switchH) / 2,
                              switchRight, L.remoteRow.top + (px(32) - switchH) / 2 + switchH};
        L.launchSwitch = RECT{switchRight - switchW, L.launchRow.top + (px(32) - switchH) / 2,
                              switchRight, L.launchRow.top + (px(32) - switchH) / 2 + switchH};
        L.card.bottom = L.launchRow.bottom + px(12);
    } else {
        const int innerX = L.card.left + px(14);
        const int innerW = L.card.right - px(12) - innerX;
        L.colW[0] = px(42);
        L.colW[1] = px(132);
        L.colW[2] = px(58);
        L.colW[3] = px(46);
        L.colX[0] = innerX;
        L.colX[1] = L.colX[0] + L.colW[0] + px(8);
        L.colX[2] = L.colX[1] + L.colW[1] + px(8);
        L.colX[3] = L.colX[2] + L.colW[2] + px(8);
        if (model.directAddresses.empty()) {
            L.networkEmpty = RECT{innerX, cardTop + px(12), innerX + innerW, cardTop + px(12) + px(32)};
            L.card.bottom = L.networkEmpty.bottom + px(12);
        } else {
            L.networkHeader = RECT{innerX, cardTop + px(12), innerX + innerW, cardTop + px(12) + px(20)};
            L.networkHeaderDividerY = L.networkHeader.bottom;
            L.networkRowStep = px(32) + px(1);
            const int rowY0 = L.networkHeaderDividerY + px(1);
            const int n = int(model.directAddresses.size());
            L.networkRows.reserve(size_t(n));
            for (int i = 0; i < n; ++i) {
                const int top = rowY0 + i * L.networkRowStep;
                L.networkRows.push_back(RECT{L.card.left + px(12), top, L.card.right - px(12), top + px(32)});
            }
            L.card.bottom = L.networkRows.back().bottom + px(12);
        }
    }

    int bottom = L.card.bottom;
    if (!settingsUi.feedback.empty()) {
        L.feedback = RECT{pad, bottom + px(12), L.width - pad, bottom + px(12) + px(28)};
        bottom = L.feedback.bottom;
    }
    L.bodyH = bottom + pad - L.bodyY;
    L.height = L.bodyH + L.notchH;
    L.above = above;
    L.anchorX = anchorX;
    return L;
}

void settingsApplyRegion() {
    if (!settingsUi.window) return;
    const SettingsLayout &L = settingsUi.layout;
    const int radius = px(18);
    const int half = px(10);
    const int bodyTop = L.bodyY;
    const int bodyBottom = L.bodyY + L.bodyH;
    HRGN body = CreateRoundRectRgn(0, bodyTop, L.width + 1, bodyBottom + 1, radius * 2, radius * 2);
    if (!body) return;
    POINT pts[3];
    if (L.above) {
        pts[0] = POINT{L.anchorX - half, bodyBottom - 1};
        pts[1] = POINT{L.anchorX + half, bodyBottom - 1};
        pts[2] = POINT{L.anchorX, L.height};
    } else {
        pts[0] = POINT{L.anchorX - half, bodyTop + 1};
        pts[1] = POINT{L.anchorX + half, bodyTop + 1};
        pts[2] = POINT{L.anchorX, 0};
    }
    HRGN notch = CreatePolygonRgn(pts, 3, WINDING);
    if (notch) {
        CombineRgn(body, body, notch, RGN_OR);
        DeleteObject(notch);
    }
    SetWindowRgn(settingsUi.window, body, TRUE);
}

void settingsSyncPortEdit(bool force) {
    if (!settingsUi.edit) return;
    if (!force && (settingsUi.tab != 0 || settingsUi.portApplyBusy || GetFocus() == settingsUi.edit)) return;
    const std::wstring text = std::to_wstring(model.directPort);
    if (getText(settingsUi.edit) != text) {
        SetWindowTextW(settingsUi.edit, text.c_str());
        if (force) SendMessageW(settingsUi.edit, EM_SETSEL, (WPARAM)-1, (LPARAM)-1);
    }
}

void settingsUpdateEditPosition() {
    if (!settingsUi.edit) return;
    if (settingsUi.tab != 0) {
        if (IsWindowVisible(settingsUi.edit)) ShowWindow(settingsUi.edit, SW_HIDE);
        return;
    }
    const RECT &f = settingsUi.layout.portField;
    const int h = px(20);
    const int x = f.left + px(8);
    const int y = f.top + (f.bottom - f.top - h) / 2;
    const int w = std::max(1, int(f.right - f.left) - px(16));
    MoveWindow(settingsUi.edit, x, y, w, h, TRUE);
    ShowWindow(settingsUi.edit, SW_SHOWNOACTIVATE);
}

void settingsRelayout() {
    if (!settingsUi.window) return;

    RECT gear = controlScreenRect(DirSettingsBtn);
    const int centerX = (gear.left + gear.right) / 2;
    POINT probe{centerX, (gear.top + gear.bottom) / 2};
    MONITORINFO mi{sizeof mi};
    if (!GetMonitorInfoW(MonitorFromPoint(probe, MONITOR_DEFAULTTONEAREST), &mi)) {
        mi.rcWork = RECT{0, 0, GetSystemMetrics(SM_CXSCREEN), GetSystemMetrics(SM_CYSCREEN)};
    }
    const RECT work = mi.rcWork;
    const int margin = px(8);
    const int width = px(360);

    SettingsLayout provisional = buildSettingsLayout(true, 0);
    const int totalH = provisional.height;

    int x = centerX - width / 2;
    const int maxX = work.right - margin - width;
    x = maxX < work.left + margin ? work.left + margin
                                  : std::clamp(x, int(work.left) + margin, maxX);

    const int gap = px(4);
    const int aboveTop = gear.top - gap - totalH;
    const int belowTop = gear.bottom + gap;
    bool above = true;
    if (aboveTop < work.top + margin) {
        if (belowTop + totalH <= work.bottom - margin) {
            above = false;
        } else {
            above = (gear.top - work.top) >= (work.bottom - gear.bottom);
        }
    }
    int y = above ? aboveTop : belowTop;
    const int minY = work.top + margin;
    const int maxY = work.bottom - margin - totalH;
    y = maxY < minY ? minY : std::clamp(y, minY, maxY);

    int anchor = std::clamp(centerX - x, px(24), width - px(24));
    SettingsLayout layout = buildSettingsLayout(above, anchor);
    settingsUi.layout = std::move(layout);

    RECT cur{};
    GetWindowRect(settingsUi.window, &cur);
    const RECT target{x, y, x + settingsUi.layout.width, y + settingsUi.layout.height};
    if (cur.left != target.left || cur.top != target.top || cur.right != target.right ||
        cur.bottom != target.bottom) {
        SetWindowPos(settingsUi.window, nullptr, target.left, target.top, target.right - target.left,
                     target.bottom - target.top, SWP_NOZORDER | SWP_NOACTIVATE);
    }
    settingsApplyRegion();
    settingsUpdateEditPosition();
}

void settingsSyncFieldBrush() {
    const COLORREF color = settingsFieldColor();
    if (settingsUi.fieldBrush && settingsUi.fieldBrushColor == color) return;
    if (settingsUi.fieldBrush) DeleteObject(settingsUi.fieldBrush);
    settingsUi.fieldBrush = CreateSolidBrush(color);
    settingsUi.fieldBrushColor = color;
}

HWND settingsWindowForResult() { return settingsUi.window; }

void settingsStartPortApply() {
    if (settingsUi.portApplyBusy || !settingsUi.edit || !model.reachable) return;
    const std::wstring text = getText(settingsUi.edit);
    errno = 0;
    wchar_t *end = nullptr;
    const unsigned long value = std::wcstoul(text.c_str(), &end, 10);
    if (errno != 0 || text.empty() || !end || *end != L'\0' || value < 1024 || value > 65535 ||
        value == 7443 || value == 17581) {
        settingsUi.feedback = T(tv::i18n::Key::DirectInvalidPort);
        settingsRelayout();
        InvalidateRect(settingsUi.window, nullptr, FALSE);
        return;
    }
    if (int(value) == model.directPort) {
        settingsUi.feedback.clear();
        settingsRelayout();
        InvalidateRect(settingsUi.window, nullptr, FALSE);
        return;
    }
    settingsUi.portApplyBusy = true;
    settingsUi.feedback.clear();
    settingsRelayout();
    InvalidateRect(settingsUi.window, nullptr, FALSE);

    HWND owner = settingsWindowForResult();
    const int port = int(value);
    std::thread([owner, port] {
        auto doc = tv::MutJsonDoc::object();
        doc.root().set("port", port);
        auto err = panel::updateDirect(doc.dump());
        auto *message = new std::wstring(err ? *err : L"");
        if (!PostMessageW(owner, kSettingsPortResultMsg, 0, LPARAM(message))) delete message;
    }).detach();
}

void settingsDrawButton(const RECT &r, const std::wstring &label, bool enabled, bool primary, bool hot,
                        bool pressed) {
    const float x = float(r.left), y = float(r.top), w = float(r.right - r.left), h = float(r.bottom - r.top);
    if (!enabled) {
        fillRoundRect(x, y, w, h, pxf(6.0f), settingsTrackColor(), settingsBorderColor(), 0.55f, 1.0f);
        drawText(label, fmtTabSemiBold.Get(), x, y, w, h, muted, DWRITE_TEXT_ALIGNMENT_CENTER);
        return;
    }
    if (primary) {
        const COLORREF top = pressed ? theme.accent : theme.accent;
        const COLORREF bottom = pressed ? theme.accent : theme.accentHover;
        fillGradientButton(x, y, w, h, pxf(6.0f), top, bottom, hot ? 0.18f : 0.10f);
        drawText(label, fmtTabSemiBold.Get(), x, y, w, h, accentText, DWRITE_TEXT_ALIGNMENT_CENTER);
    } else {
        fillRoundRect(x, y, w, h, pxf(6.0f), hot ? settingsHoverColor() : settingsTrackColor(),
                      settingsBorderColor(), 1.0f, 1.0f);
        drawText(label, fmtTabSemiBold.Get(), x, y, w, h, ink, DWRITE_TEXT_ALIGNMENT_CENTER);
    }
}

std::wstring settingsInterfaceType(const std::wstring &label) {
    const size_t dot = label.find(L" · ");
    if (dot != std::wstring::npos) return label.substr(0, dot);
    return label.empty() ? L"LAN" : label;
}

void settingsPaint(HWND w) {
    ensureD2D();
    if (!theme.d2dRT || !theme.dwFactory) return;
    PAINTSTRUCT ps{};
    HDC dc = BeginPaint(w, &ps);
    RECT client{};
    GetClientRect(w, &client);
    const int cw = std::max(1L, client.right), ch = std::max(1L, client.bottom);
    HDC mem = CreateCompatibleDC(dc);
    HBITMAP bmp = CreateCompatibleBitmap(dc, cw, ch);
    HGDIOBJ oldBmp = SelectObject(mem, bmp);
    RECT lr{0, 0, cw, ch};
    theme.drawingPanel = false;
    auto *rt = theme.d2dRT.Get();
    rt->BindDC(mem, &lr);
    rt->BeginDraw();
    rt->SetTransform(D2D1::Matrix3x2F::Identity());
    rt->Clear(d2dColor(settingsSurfaceColor()));

    const SettingsLayout &L = settingsUi.layout;
    if (L.width <= 0 || L.height <= 0) {
        rt->EndDraw();
        SelectObject(mem, oldBmp);
        DeleteObject(bmp);
        DeleteDC(mem);
        EndPaint(w, &ps);
        return;
    }

    const float W = float(L.width), bodyY = float(L.bodyY), bodyH = float(L.bodyH);
    fillRoundRect(0.0f, bodyY, W, bodyH, pxf(18.0f), settingsSurfaceColor(), settingsBorderColor(), 1.0f, 1.0f);

    const float half = float(px(10));
    const float ax = float(L.anchorX);
    const float baseY = L.above ? bodyY + bodyH : bodyY;
    const float tipY = L.above ? float(L.height) + pxf(1.0f) : -pxf(1.0f);
    auto surfBr = makeBrush(settingsSurfaceColor());
    rt->FillRectangle(D2D1::RectF(ax - half, std::min(baseY, tipY) - pxf(2.0f), ax + half,
                                  std::max(baseY, tipY) + pxf(2.0f)),
                      surfBr.Get());
    auto borderBr = makeBrush(settingsBorderColor());
    rt->DrawLine(D2D1::Point2F(ax - half, baseY), D2D1::Point2F(ax, tipY), borderBr.Get(), 1.0f);
    rt->DrawLine(D2D1::Point2F(ax, tipY), D2D1::Point2F(ax + half, baseY), borderBr.Get(), 1.0f);

    // Segmented tabs.
    const RECT &tab = L.tabBar;
    fillRoundRect(float(tab.left), float(tab.top), float(tab.right - tab.left), float(tab.bottom - tab.top),
                  pxf(8.0f), settingsTrackColor(), settingsBorderColor(), 1.0f, 1.0f);
    const int inset = px(2);
    const int innerW = int(tab.right - tab.left) - 2 * inset;
    const float segW = innerW / 3.0f;
    const int selected = std::clamp(settingsUi.tab, 0, 2);
    const float selX = float(tab.left + inset) + float(selected) * segW;
    fillRoundRect(selX + 1.0f, float(tab.top + inset), std::max(1.0f, segW - 2.0f),
                  float(tab.bottom - tab.top - 2 * inset), pxf(6.0f), settingsSelectedColor(),
                  settingsBorderColor(), 0.35f, 1.0f);
    const tv::i18n::Key tabKeys[3] = {tv::i18n::Key::SettingsTabBasic, tv::i18n::Key::SettingsTabSystem,
                                      tv::i18n::Key::SettingsTabNetwork};
    const float labelW = float(tab.right - tab.left) / 3.0f;
    for (int i = 0; i < 3; ++i) {
        drawText(T(tabKeys[i]), i == selected ? fmtTabSemiBold.Get() : fmtTabMedium.Get(),
                 float(tab.left) + float(i) * labelW, float(tab.top), labelW, float(tab.bottom - tab.top),
                 i == selected ? ink : muted, DWRITE_TEXT_ALIGNMENT_CENTER);
    }

    // Card shell.
    fillRoundRect(float(L.card.left), float(L.card.top), float(L.card.right - L.card.left),
                  float(L.card.bottom - L.card.top), pxf(12.0f), settingsCardColor(), settingsBorderColor(), 1.0f,
                  1.0f);
    auto dividerBr = makeBrush(settingsDividerColor());
    const float cardInnerLeft = float(L.card.left + px(12));
    const float cardInnerRight = float(L.card.right - px(12));

    if (settingsUi.tab == 0) {
        drawText(T(tv::i18n::Key::DirectPortPopoverTitle), fmtTabMedium.Get(),
                 float(L.card.left + px(12)), float(L.portLabelY), float(L.card.right - L.card.left - px(24)),
                 float(px(16)), ink, DWRITE_TEXT_ALIGNMENT_LEADING);
        const bool portFocus = GetFocus() == settingsUi.edit;
        fillRoundRect(float(L.portField.left), float(L.portField.top), float(L.portField.right - L.portField.left),
                      float(L.portField.bottom - L.portField.top), pxf(6.0f), settingsFieldColor(),
                      portFocus ? theme.accent : settingsBorderColor(), 1.0f, 1.0f);
        settingsDrawButton(L.applyBtn, T(tv::i18n::Key::DirectApplyBtn),
                           model.reachable && !settingsUi.portApplyBusy, true,
                           settingsUi.hover == SettingsHit::PortApply, settingsUi.pressed == SettingsHit::PortApply);

        drawText(T(tv::i18n::Key::DirectTokenTitle), fmtTabMedium.Get(), float(L.card.left + px(12)),
                 float(L.tokenLabelY), float(L.card.right - L.card.left - px(24)), float(px(16)), ink,
                 DWRITE_TEXT_ALIGNMENT_LEADING);
        fillRoundRect(float(L.tokenField.left), float(L.tokenField.top),
                      float(L.tokenField.right - L.tokenField.left), float(L.tokenField.bottom - L.tokenField.top),
                      pxf(6.0f), settingsFieldColor(), settingsBorderColor(), 1.0f, 1.0f);
        drawText(L"••••••", fmtMono.Get(), float(L.tokenField.left + px(8)), float(L.tokenField.top),
                 float(L.tokenField.right - L.tokenField.left - px(16)), float(L.tokenField.bottom - L.tokenField.top),
                 muted, DWRITE_TEXT_ALIGNMENT_LEADING);
        const bool rotateEnabled = model.reachable && model.directEnabled && !settingsUi.portApplyBusy;
        settingsDrawButton(L.rotateBtn, T(tv::i18n::Key::DirectTokenRotate), rotateEnabled, true,
                           settingsUi.hover == SettingsHit::TokenRotate, settingsUi.pressed == SettingsHit::TokenRotate);
        rt->DrawLine(D2D1::Point2F(cardInnerLeft, float(L.dividerY) + 0.5f),
                     D2D1::Point2F(cardInnerRight, float(L.dividerY) + 0.5f), dividerBr.Get(), 1.0f);
    } else if (settingsUi.tab == 1) {
        const bool remoteEnabled = !serviceBusy;
        const bool launchEnabled = model.reachable && !settingsBusy;
        const RECT rows[2] = {L.remoteRow, L.launchRow};
        const RECT sws[2] = {L.remoteSwitch, L.launchSwitch};
        const SettingsHit hits[2] = {SettingsHit::RemoteUnlock, SettingsHit::LaunchAtLogin};
        const tv::i18n::Key labels[2] = {tv::i18n::Key::RemoteUnlockLabel, tv::i18n::Key::LaunchAtLoginLabel};
        const bool states[2] = {model.remoteUnlock, model.login};
        const bool enabled[2] = {remoteEnabled, launchEnabled};
        for (int i = 0; i < 2; ++i) {
            if (enabled[i] && settingsUi.hover == hits[i])
                fillRoundRect(float(rows[i].left), float(rows[i].top), float(rows[i].right - rows[i].left),
                              float(rows[i].bottom - rows[i].top), pxf(6.0f), settingsHoverColor(), theme.line, 0.0f, 0.0f);
            drawText(T(labels[i]), fmtTabMedium.Get(), float(rows[i].left + px(2)), float(rows[i].top),
                     float(rows[i].right - rows[i].left - px(44)), float(rows[i].bottom - rows[i].top), ink,
                     DWRITE_TEXT_ALIGNMENT_LEADING);
            drawToggleSwitch(float(sws[i].left), float(sws[i].top), float(sws[i].right - sws[i].left),
                             float(sws[i].bottom - sws[i].top), states[i] ? 1.0f : 0.0f,
                             enabled[i] && settingsUi.hover == hits[i], enabled[i]);
        }
        const float divY = float(L.remoteRow.bottom) + 0.5f;
        rt->DrawLine(D2D1::Point2F(cardInnerLeft, divY), D2D1::Point2F(cardInnerRight, divY), dividerBr.Get(),
                     1.0f);
    } else if (!model.directAddresses.empty()) {
        const tv::i18n::Key headers[4] = {tv::i18n::Key::SettingsType, tv::i18n::Key::SettingsIp,
                                          tv::i18n::Key::SettingsPort, tv::i18n::Key::SettingsStatus};
        for (int c = 0; c < 4; ++c) {
            drawText(T(headers[c]), fmtTabSemiBold.Get(), float(L.colX[c]), float(L.networkHeader.top),
                     float(L.colW[c]), float(L.networkHeader.bottom - L.networkHeader.top), muted,
                     c < 2 ? DWRITE_TEXT_ALIGNMENT_LEADING : DWRITE_TEXT_ALIGNMENT_CENTER);
        }
        rt->DrawLine(D2D1::Point2F(cardInnerLeft, float(L.networkHeaderDividerY) + 0.5f),
                     D2D1::Point2F(cardInnerRight, float(L.networkHeaderDividerY) + 0.5f), dividerBr.Get(), 1.0f);
        for (size_t i = 0; i < L.networkRows.size(); ++i) {
            const RECT &row = L.networkRows[i];
            const auto &addr = model.directAddresses[i];
            const std::wstring type = settingsInterfaceType(addr.label);
            const std::wstring ip = addr.address.empty() ? addr.label : addr.address;
            const float rowH = float(row.bottom - row.top);
            drawText(type, fmtMono.Get(), float(L.colX[0]), float(row.top), float(L.colW[0]), rowH,
                     type == L"LAN" ? accent : muted, DWRITE_TEXT_ALIGNMENT_LEADING);
            drawText(ip, fmtMono.Get(), float(L.colX[1]), float(row.top), float(L.colW[1]), rowH, ink,
                     DWRITE_TEXT_ALIGNMENT_LEADING);
            drawText(std::to_wstring(model.directPort), fmtMono.Get(), float(L.colX[2]), float(row.top),
                     float(L.colW[2]), rowH, ink, DWRITE_TEXT_ALIGNMENT_CENTER);
            const float dotX = float(L.colX[3]) + float(L.colW[3]) * 0.5f;
            const float dotY = float(row.top) + rowH * 0.5f;
            const bool on = model.directEnabled && model.directError.empty();
            auto dot = makeBrush(on ? accent : muted);
            rt->FillEllipse(D2D1::Ellipse(D2D1::Point2F(dotX, dotY), pxf(4.2f), pxf(4.2f)), dot.Get());
            if (i + 1 < L.networkRows.size()) {
                rt->DrawLine(D2D1::Point2F(cardInnerLeft, float(row.bottom) + 0.5f),
                             D2D1::Point2F(cardInnerRight, float(row.bottom) + 0.5f), dividerBr.Get(), 1.0f);
            }
        }
    } else {
        drawText(T(tv::i18n::Key::DirectStatusNoInterface), fmtSmall.Get(), float(L.networkEmpty.left),
                 float(L.networkEmpty.top), float(L.networkEmpty.right - L.networkEmpty.left),
                 float(L.networkEmpty.bottom - L.networkEmpty.top), muted, DWRITE_TEXT_ALIGNMENT_LEADING);
    }

    if (!settingsUi.feedback.empty()) {
        drawText(settingsUi.feedback, fmtSmall.Get(), float(L.feedback.left), float(L.feedback.top),
                 float(L.feedback.right - L.feedback.left), float(L.feedback.bottom - L.feedback.top), warnOrange,
                 DWRITE_TEXT_ALIGNMENT_LEADING, false, true);
    }

    const HRESULT hr = rt->EndDraw();
    if (SUCCEEDED(hr)) BitBlt(dc, 0, 0, cw, ch, mem, 0, 0, SRCCOPY);
    SelectObject(mem, oldBmp);
    DeleteObject(bmp);
    DeleteDC(mem);
    EndPaint(w, &ps);
}

SettingsHit settingsHitTest(int x, int y) {
    POINT pt{x, y};
    const SettingsLayout &L = settingsUi.layout;
    if (PtInRect(&L.tabBar, pt)) {
        const int third = std::max(1, int(L.tabBar.right - L.tabBar.left) / 3);
        if (x < L.tabBar.left + third) return SettingsHit::TabBasic;
        if (x < L.tabBar.left + third * 2) return SettingsHit::TabSystem;
        return SettingsHit::TabNetwork;
    }
    if (settingsUi.tab == 0) {
        if (PtInRect(&L.portField, pt)) return SettingsHit::PortField;
        if (PtInRect(&L.applyBtn, pt)) return SettingsHit::PortApply;
        if (PtInRect(&L.rotateBtn, pt)) return SettingsHit::TokenRotate;
    } else if (settingsUi.tab == 1) {
        if (PtInRect(&L.remoteRow, pt)) return SettingsHit::RemoteUnlock;
        if (PtInRect(&L.launchRow, pt)) return SettingsHit::LaunchAtLogin;
    }
    return SettingsHit::None;
}

bool settingsHitInteractive(SettingsHit hit) { return hit != SettingsHit::None; }

void settingsClose(bool autoClosed) {
    if (!settingsUi.window) return;
    if (autoClosed) settingsUi.autoClosedAt = GetTickCount64();
    settingsUi.shown = false;
    DestroyWindow(settingsUi.window);
}

void settingsSelectTab(int index) {
    index = std::clamp(index, 0, 2);
    if (index == settingsUi.tab) return;
    settingsUi.tab = index;
    settingsUi.hover = SettingsHit::None;
    settingsUi.pressed = SettingsHit::None;
    if (index == 0) settingsSyncPortEdit(true);
    settingsRelayout();
    if (index != 0 && settingsUi.window) SetFocus(settingsUi.window);
    if (settingsUi.window) InvalidateRect(settingsUi.window, nullptr, FALSE);
}

void settingsPerformHit(SettingsHit hit) {
    switch (hit) {
        case SettingsHit::TabBasic: settingsSelectTab(0); break;
        case SettingsHit::TabSystem: settingsSelectTab(1); break;
        case SettingsHit::TabNetwork: settingsSelectTab(2); break;
        case SettingsHit::PortField:
            if (settingsUi.edit) SetFocus(settingsUi.edit);
            break;
        case SettingsHit::PortApply: settingsStartPortApply(); break;
        case SettingsHit::TokenRotate:
            if (model.reachable && model.directEnabled) {
                settingsUi.feedback.clear();
                auto doc = tv::MutJsonDoc::object();
                doc.root().set("rotateToken", true);
                sendDirectAction(doc.dump());
                settingsRelayout();
                InvalidateRect(settingsUi.window, nullptr, FALSE);
            }
            break;
        case SettingsHit::RemoteUnlock:
            toggleRemoteUnlockSetting();
            break;
        case SettingsHit::LaunchAtLogin:
            toggleLaunchAtLoginSetting();
            break;
        default: break;
    }
}

LRESULT CALLBACK settingsEditProc(HWND h, UINT msg, WPARAM a, LPARAM b, UINT_PTR, DWORD_PTR) {
    if (msg == WM_KEYDOWN) {
        if (a == VK_RETURN) {
            settingsStartPortApply();
            return 0;
        }
        if (a == VK_ESCAPE) {
            if (settingsUi.window) PostMessageW(settingsUi.window, WM_CLOSE, 0, 0);
            return 0;
        }
    }
    return DefSubclassProc(h, msg, a, b);
}

LRESULT CALLBACK settingsWndProc(HWND w, UINT msg, WPARAM a, LPARAM b) {
    switch (msg) {
        case WM_ERASEBKGND:
            return 1;
        case WM_PAINT:
            settingsPaint(w);
            return 0;
        case WM_ACTIVATE:
            if (LOWORD(a) == WA_INACTIVE && settingsUi.shown && settingsUi.window == w) settingsClose(true);
            return 0;
        case WM_CLOSE:
            settingsClose(false);
            return 0;
        case WM_DESTROY:
            settingsUi.shown = false;
            if (settingsUi.fieldBrush) {
                DeleteObject(settingsUi.fieldBrush);
                settingsUi.fieldBrush = nullptr;
                settingsUi.fieldBrushColor = CLR_INVALID;
            }
            if (settingsUi.editFont) {
                DeleteObject(settingsUi.editFont);
                settingsUi.editFont = nullptr;
            }
            settingsUi.edit = nullptr;
            settingsUi.window = nullptr;
            settingsUi.trackingMouse = false;
            settingsUi.hover = settingsUi.pressed = SettingsHit::None;
            settingsUi.portApplyBusy = false;
            return 0;
        case WM_KEYDOWN:
            if (a == VK_ESCAPE) {
                settingsClose(false);
                return 0;
            }
            break;
        case WM_MOUSEMOVE: {
            if (!settingsUi.trackingMouse) {
                TRACKMOUSEEVENT tme{sizeof tme, TME_LEAVE, w, 0};
                if (TrackMouseEvent(&tme)) settingsUi.trackingMouse = true;
            }
            const SettingsHit hit = settingsHitTest(GET_X_LPARAM(b), GET_Y_LPARAM(b));
            if (hit != settingsUi.hover) {
                settingsUi.hover = hit;
                InvalidateRect(w, nullptr, FALSE);
            }
            return 0;
        }
        case WM_MOUSELEAVE:
            settingsUi.trackingMouse = false;
            if (settingsUi.hover != SettingsHit::None) {
                settingsUi.hover = SettingsHit::None;
                InvalidateRect(w, nullptr, FALSE);
            }
            return 0;
        case WM_LBUTTONDOWN: {
            const SettingsHit hit = settingsHitTest(GET_X_LPARAM(b), GET_Y_LPARAM(b));
            if (hit == SettingsHit::PortField) {
                if (settingsUi.edit) SetFocus(settingsUi.edit);
                return 0;
            }
            SetFocus(w);
            settingsUi.pressed = settingsHitInteractive(hit) ? hit : SettingsHit::None;
            if (settingsUi.pressed != SettingsHit::None) SetCapture(w);
            InvalidateRect(w, nullptr, FALSE);
            return 0;
        }
        case WM_LBUTTONUP: {
            const SettingsHit hit = settingsHitTest(GET_X_LPARAM(b), GET_Y_LPARAM(b));
            const SettingsHit pressed = settingsUi.pressed;
            settingsUi.pressed = SettingsHit::None;
            if (GetCapture() == w) ReleaseCapture();
            if (pressed != SettingsHit::None && pressed == hit) settingsPerformHit(hit);
            InvalidateRect(w, nullptr, FALSE);
            return 0;
        }
        case WM_CAPTURECHANGED:
            settingsUi.pressed = SettingsHit::None;
            InvalidateRect(w, nullptr, FALSE);
            return 0;
        case WM_SETCURSOR:
            if (LOWORD(b) == HTCLIENT) {
                POINT pt{};
                GetCursorPos(&pt);
                ScreenToClient(w, &pt);
                if (settingsHitInteractive(settingsHitTest(pt.x, pt.y))) {
                    SetCursor(LoadCursorW(nullptr, IDC_HAND));
                    return TRUE;
                }
            }
            break;
        case WM_COMMAND:
            if (LOWORD(a) == kSettingsPortEditId && (HIWORD(a) == EN_SETFOCUS || HIWORD(a) == EN_KILLFOCUS)) {
                InvalidateRect(w, nullptr, FALSE);
                return 0;
            }
            break;
        case WM_CTLCOLOREDIT:
            if ((HWND)b == settingsUi.edit) {
                settingsSyncFieldBrush();
                SetBkColor(HDC(a), settingsFieldColor());
                SetTextColor(HDC(a), theme.ink);
                return (LRESULT)settingsUi.fieldBrush;
            }
            break;
        case kSettingsPortResultMsg: {
            std::unique_ptr<std::wstring> error(reinterpret_cast<std::wstring *>(b));
            settingsUi.portApplyBusy = false;
            if (error && !error->empty()) {
                settingsUi.feedback = *error;
            } else {
                settingsUi.feedback.clear();
                refresh();
            }
            settingsRelayout();
            InvalidateRect(w, nullptr, FALSE);
            return 0;
        }
        default:
            break;
    }
    return DefWindowProcW(w, msg, a, b);
}

void settingsEnsureClass() {
    WNDCLASSW wc{};
    if (GetClassInfoW(GetModuleHandleW(nullptr), kSettingsClass, &wc)) return;
    wc.style = CS_DROPSHADOW;
    wc.lpfnWndProc = settingsWndProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kSettingsClass;
    RegisterClassW(&wc);
}

void settingsOpen() {
    settingsEnsureClass();
    settingsUi.tab = 0;
    settingsUi.feedback.clear();
    settingsUi.portApplyBusy = false;
    settingsUi.hover = settingsUi.pressed = SettingsHit::None;
    settingsUi.layout = {};
    settingsUi.trackingMouse = false;

    HWND hwnd = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_TOPMOST, kSettingsClass, kSettingsTitle,
                                WS_POPUP | WS_CLIPCHILDREN,
                                0, 0, px(360), px(100), mainWindow, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!hwnd) return;
    settingsUi.window = hwnd;

    settingsUi.editFont = CreateFontW(-px(13), 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
                                      OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_NATURAL_QUALITY,
                                      DEFAULT_PITCH, L"Consolas");
    settingsUi.edit = CreateWindowExW(0, L"EDIT", L"", WS_CHILD | WS_VISIBLE | ES_NUMBER | ES_AUTOHSCROLL | WS_TABSTOP,
                                      0, 0, 1, 1, hwnd, (HMENU)(INT_PTR)kSettingsPortEditId,
                                      GetModuleHandleW(nullptr), nullptr);
    if (settingsUi.edit) {
        if (settingsUi.editFont) SendMessageW(settingsUi.edit, WM_SETFONT, (WPARAM)settingsUi.editFont, TRUE);
        SendMessageW(settingsUi.edit, EM_SETLIMITTEXT, 5, 0);
        SetWindowSubclass(settingsUi.edit, settingsEditProc, 1, 0);
    }
    settingsSyncPortEdit(true);
    settingsRelayout();
    ShowWindow(hwnd, SW_SHOWNORMAL);
    settingsUpdateEditPosition();
    if (settingsUi.edit)
        RedrawWindow(settingsUi.edit, nullptr, nullptr, RDW_ERASE | RDW_INVALIDATE | RDW_UPDATENOW);
    SetForegroundWindow(hwnd);
    SetFocus(hwnd);
    settingsUi.shown = true;
    InvalidateRect(hwnd, nullptr, FALSE);
}

} // namespace

void toggleSettingsPopover() {
    if (settingsUi.window) {
        settingsClose(false);
        return;
    }
    if (GetTickCount64() - settingsUi.autoClosedAt < 300) return;
    settingsOpen();
}

void refreshSettingsPopover() {
    if (!settingsUi.window) return;
    if (settingsUi.tab == 0) settingsSyncPortEdit(false);
    settingsRelayout();
    InvalidateRect(settingsUi.window, nullptr, FALSE);
}

void closeSettingsPopover() {
    if (settingsUi.window) settingsClose(false);
}

} // namespace panel_ui
