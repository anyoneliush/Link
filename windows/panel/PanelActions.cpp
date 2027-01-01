#include "PanelState.h"
#include "WinFs.h"

namespace panel_ui {

LRESULT CALLBACK hoverProc(HWND w, UINT msg, WPARAM a, LPARAM b, UINT_PTR subclassId, DWORD_PTR) {
    if (msg == WM_ERASEBKGND)
        return 1;
    if (msg == WM_MOUSEMOVE && hotButton != w) {
        auto old = hotButton;
        hotButton = w;
        if (old)
            InvalidateRect(old, nullptr, FALSE);
        TRACKMOUSEEVENT track{sizeof track, TME_LEAVE, w, 0};
        TrackMouseEvent(&track);
        InvalidateRect(w, nullptr, FALSE);
    }
    if ((msg == WM_MOUSELEAVE || msg == WM_NCDESTROY) && hotButton == w) {
        hotButton = nullptr;
        if (msg == WM_MOUSELEAVE)
            InvalidateRect(w, nullptr, FALSE);
    }
    if (msg == WM_NCDESTROY) {
        RemoveWindowSubclass(w, hoverProc, subclassId);
    }
    return DefSubclassProc(w, msg, a, b);
}

void refresh() {
    if (busy || IsIconic(window))
        return;
    busy = true;
    auto change = pending;
    pending.reset();
    HWND owner = window;
    std::thread([owner, change] {
        auto result = std::make_unique<Snapshot>(fetch(change));
        if (PostMessageW(owner, fetched, change.has_value(), (LPARAM)result.get()))
            result.release();
    }).detach();
}

std::wstring currentDirectShareUrl() {
    if (model.directAddresses.empty())
        return {};
    int idx = std::clamp(directAddrIndex, 0, int(model.directAddresses.size()) - 1);
    const auto &a = model.directAddresses[idx];
    return a.shareUrl.empty() ? a.url : a.shareUrl;
}

std::wstring currentDirectQrUrl() {
    if (model.directAddresses.empty())
        return {};
    int idx = std::clamp(directAddrIndex, 0, int(model.directAddresses.size()) - 1);
    const auto &a = model.directAddresses[idx];
    if (!a.qrUrl.empty())
        return a.qrUrl;
    return a.shareUrl.empty() ? a.url : a.shareUrl;
}

void copyTextToClipboard(const std::wstring &text, UINT timerId, UINT durationMs) {
    if (text.empty())
        return;
    size_t bytes = (text.size() + 1) * sizeof(wchar_t);
    auto mem = GlobalAlloc(GMEM_MOVEABLE, bytes);
    if (mem) {
        if (auto p = GlobalLock(mem)) {
            memcpy(p, text.c_str(), bytes);
            GlobalUnlock(mem);
            if (OpenClipboard(window)) {
                bool ok = EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, mem);
                CloseClipboard();
                if (ok) {
                    if (timerId == 4)
                        directCopied = true;
                    if (timerId == 13)
                        dirAiCopied = true;
                    if (timerId) {
                        SetTimer(window, timerId, durationMs, nullptr);
                        render();
                    }
                    return;
                }
            }
        }
        GlobalFree(mem);
    }
    MessageBoxW(window, T(tv::i18n::Key::ErrClipboardBusy).c_str(), T(tv::i18n::Key::AppTitle).c_str(),
                MB_ICONINFORMATION);
}

static std::wstring redactTokens(const std::wstring &input) {
    std::wstring out;
    out.reserve(input.size());
    auto isWord = [](wchar_t c) {
        return (c >= L'a' && c <= L'z') || (c >= L'A' && c <= L'Z') || (c >= L'0' && c <= L'9') || c == L'_';
    };
    auto isDelim = [](wchar_t c) {
        return c == L' ' || c == L'\t' || c == L'\r' || c == L'\n' || c == L'&' || c == L'\'' || c == L'"' ||
               c == L'`' || c == L',' || c == L';' || c == L')' || c == L']';
    };
    const size_t n = input.size();
    for (size_t i = 0; i < n;) {
        bool boundary = (i == 0) || !isWord(input[i - 1]);
        if (boundary && i + 6 <= n &&
            (input[i] == L't' || input[i] == L'T') &&
            (input[i + 1] == L'o' || input[i + 1] == L'O') &&
            (input[i + 2] == L'k' || input[i + 2] == L'K') &&
            (input[i + 3] == L'e' || input[i + 3] == L'E') &&
            (input[i + 4] == L'n' || input[i + 4] == L'N') &&
            input[i + 5] == L'=') {
            out += L"token=<redacted>";
            i += 6;
            while (i < n && !isDelim(input[i])) ++i;
            continue;
        }
        out.push_back(input[i++]);
    }
    return out;
}

void copyAiPrompt(const std::wstring &context, const std::wstring &rawError, const std::wstring &status,
                  UINT timerId) {
    const bool isZh = (appliedLanguage == "zh-Hans" || appliedLanguage == "zh-Hant");
    const std::wstring ver = tv::i18n::toWide(
        model.updateCurrent.empty() ? tv::updater::currentVersion() : model.updateCurrent);
    const std::wstring cleanCtx = redactTokens(context);
    const std::wstring cleanErr = redactTokens(rawError);
    const std::wstring cleanStatus = redactTokens(status);
    std::wstring prompt;
    if (isZh) {
        prompt = L"参考 https://tailremote.com/SKILL.md 排查以下问题：\r\n"
                 L"平台: Windows\r\n"
                 L"版本: " + ver + L"\r\n"
                 L"场景: " + cleanCtx + L"\r\n"
                 L"错误: " + cleanErr + L"\r\n"
                 L"状态: " + cleanStatus;
    } else {
        prompt = L"Troubleshoot this issue using https://tailremote.com/SKILL.md:\r\n"
                 L"Platform: Windows\r\n"
                 L"Version: " + ver + L"\r\n"
                 L"Context: " + cleanCtx + L"\r\n"
                 L"Error: " + cleanErr + L"\r\n"
                 L"Status: " + cleanStatus;
    }
    copyTextToClipboard(prompt, timerId, 2000);
}

void pumpDirectToggleQueue() {
    if (directToggleInFlight || !desiredDirectEnabled.has_value())
        return;
    bool target = *desiredDirectEnabled;
    desiredDirectEnabled.reset();
    directToggleInFlight = true;
    HWND owner = window;
    std::thread([owner, target] {
        auto doc = tv::MutJsonDoc::object();
        doc.root().set("enabled", target);
        auto err = updateDirect(doc.dump());
        auto *ptr = err ? new std::wstring(*err) : nullptr;
        if (!PostMessageW(owner, directToggleStepDone, target ? 1 : 0, (LPARAM)ptr))
            delete ptr;
    }).detach();
}

void toggleDirectOptimistic(bool next) {
    model.directEnabled = next;
    model.directError.clear();
    desiredDirectEnabled = next;
    if (!next && portWindow)
        DestroyWindow(portWindow);
    render();
    pumpDirectToggleQueue();
}

void sendDirectAction(std::string payload) {
    HWND owner = window;
    std::thread([owner, payload = std::move(payload)] {
        auto err = updateDirect(payload);
        auto *ptr = err ? new std::wstring(*err) : nullptr;
        if (!PostMessageW(owner, directDone, 0, (LPARAM)ptr))
            delete ptr;
    }).detach();
}

void toggleRemoteUnlockSetting() {
    if (serviceBusy) return;
    bool enable = !model.remoteUnlock;
    serviceBusy = true;
    render();
    HWND owner = window;
    std::thread([owner, enable] {
        wchar_t selfPath[MAX_PATH]{};
        GetModuleFileNameW(nullptr, selfPath, MAX_PATH);
        auto hostExe = tv::fs::join(tv::fs::parentPath(selfPath), L"Link.exe");
        SHELLEXECUTEINFOW sei{sizeof sei};
        sei.fMask = SEE_MASK_NOCLOSEPROCESS;
        sei.hwnd = owner;
        sei.lpVerb = L"runas";
        sei.lpFile = hostExe.c_str();
        sei.lpParameters = enable ? L"--install-service" : L"--uninstall-service";
        sei.nShow = SW_HIDE;
        DWORD err = 0;
        if (!ShellExecuteExW(&sei)) {
            err = GetLastError();
        } else if (sei.hProcess) {
            WaitForSingleObject(sei.hProcess, 15000);
            DWORD code = 1;
            if (GetExitCodeProcess(sei.hProcess, &code) && code != 0)
                err = code;
            CloseHandle(sei.hProcess);
        }
        PostMessageW(owner, serviceDone, enable ? 1 : 0, LPARAM(err));
    }).detach();
}

void toggleLaunchAtLoginSetting() {
    if (!model.reachable || settingsBusy) return;
    pending = !model.login;
    settingsBusy = true;
    render();
    refresh();
}

void activate(int id) {
    if (!id || !controls[id].visible || !controls[id].enabled) return;
    switch (id) {
    case RemoteUnlock: {
        toggleRemoteUnlockSetting();
        return;
    }
    case WinMinBtn: {
        ShowWindow(window, SW_MINIMIZE);
        return;
    }
    case WinCloseBtn: {
        PostMessageW(window, WM_CLOSE, 0, 0);
        return;
    }
    case DirCopyAiBtn: {
        if (!model.directError.empty()) {
            std::wstring st = L"enabled=" + std::wstring(model.directEnabled ? L"true" : L"false") +
                              L", port=" + std::to_wstring(model.directPort) +
                              L", interfaces=" + std::to_wstring(model.directAddresses.size());
            copyAiPrompt(L"Direct Network (port " + std::to_wstring(model.directPort) + L")",
                         model.directError, st, 13);
        }
        return;
    }
    case FooterVersion: {
        if constexpr (tv::updater::kTemporarilyDisabled) return;
        const bool isInFlight = dialogs.updateApplyBusy || model.updateState == "downloading" ||
                                model.updateState == "verifying" || model.updateState == "installing";
        if (isInFlight) return;
        if (model.updateState == "available") {
            startUpdateCheck(true);
        } else if (model.updateState == "error") {
            startUpdateInstall();
        } else {
            startUpdateCheck(true);
        }
        return;
    }
    case DirToggle: {
        toggleDirectOptimistic(!model.directEnabled);
        return;
    }
    case DirPortPill: {
        openPortPopover();
        return;
    }
    case DirAddrCombo: {
        std::vector<PopupMenuItem> items;
        for (size_t i = 0; i < model.directAddresses.size(); ++i) {
            items.push_back({UINT(3000 + i), model.directAddresses[i].label, int(i) == directAddrIndex, false});
        }
        RECT r = controlScreenRect(DirAddrCombo);
        UINT choice = showPopupMenu(window, r.left, r.bottom + px(4), items);
        if (!window || !IsWindow(window))
            return;
        if (choice >= 3000 && choice < 3000 + model.directAddresses.size()) {
            directAddrIndex = int(choice - 3000);
            render();
        }
        return;
    }
    case DirCopyBtn: {
        copyTextToClipboard(currentDirectShareUrl(), 4);
        return;
    }
    case DirResetBtn: {
        auto doc = tv::MutJsonDoc::object();
        doc.root().set("rotateToken", true);
        sendDirectAction(doc.dump());
        return;
    }
    case DirSettingsBtn: {
        toggleSettingsPopover();
        return;
    }
    case Login: {
        toggleLaunchAtLoginSetting();
        return;
    }
    }
}

} // namespace panel_ui
