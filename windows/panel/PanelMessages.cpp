#include "PanelState.h"
#include "WinFs.h"

namespace panel_ui {

LRESULT handlePanelTimer(HWND w, UINT_PTR timer) {
    if (timer == 1)
        refresh();
    if (timer == 4) {
        directCopied = false;
        KillTimer(w, 4);
        render();
    }
    if (timer == 13) {
        dirAiCopied = false;
        KillTimer(w, 13);
        render();
    }
    if (timer == 8) {
        if (model.updateState == "verifying" || model.updateState == "installing") {
            dialogs.updateSpinAngle = std::fmod(dialogs.updateSpinAngle + 12.0f, 360.0f);
            invalidateControl(FooterVersion);
        } else {
            KillTimer(w, 8);
        }
    }
    if (timer == 7) {
        LARGE_INTEGER now{};
        QueryPerformanceCounter(&now);
        double dtSec = (animQpcFreq.QuadPart > 0 && animLastQpc.QuadPart > 0)
                           ? double(now.QuadPart - animLastQpc.QuadPart) / double(animQpcFreq.QuadPart)
                           : (1.0 / 60.0);
        animLastQpc = now;
        dtSec = std::clamp(dtSec, 0.001, 0.05);

        const float alphaH = 1.0f - std::exp(float(-dtSec * 22.0));
        const float alphaT = 1.0f - std::exp(float(-dtSec * 26.0));
        float targetT = model.directEnabled ? 1.0f : 0.0f;
        float dh = targetCardH - currentCardH;
        float dt = targetT - toggleAnim;
        bool doneH = std::fabs(dh) < 0.5f;
        bool doneT = std::fabs(dt) < 0.01f;
        currentCardH = doneH ? targetCardH : (currentCardH + dh * alphaH);
        toggleAnim = doneT ? targetT : (toggleAnim + dt * alphaT);

        layout();
        if (doneH && doneT) KillTimer(w, 7);
    }
    if (timer == 5) {
        KillTimer(w, 5);
        if (startupShowVddGuide) {
            startupShowVddGuide = false;
            openVddDialog();
        } else {
            bool manual = startupManualCheck;
            startupManualCheck = false;
            startupSilentCheck = false;
            startUpdateCheck(manual);
        }
    }
    if (timer == 6) {
        startUpdateCheck(false);
    }
    return 0;
}

LRESULT handlePanelAppMessage(HWND w, UINT msg, WPARAM a, LPARAM b) {
    switch (msg) {
    case vddStageMsg: {
        if (vddWindow && vddStatusLbl) {
            auto key = (a == 0) ? tv::i18n::Key::VddDownloading
                     : (a == 1) ? tv::i18n::Key::VddVerifying
                                : tv::i18n::Key::VddInstalling;
            SetWindowTextW(vddStatusLbl, T(key).c_str());
            InvalidateRect(vddWindow, nullptr, FALSE);
        }
        return 0;
    }
    case vddInstallDone: {
        std::unique_ptr<tv::vdd::InstallResult> res((tv::vdd::InstallResult *)b);
        vddBusy = false;
        if (!window || !IsWindow(w))
            return 0;
        if (res && res->ok) {
            if (vddWindow)
                DestroyWindow(vddWindow);
            refresh();
            return 0;
        }
        if (vddWindow) {
            SetWindowTextW(vddStatusLbl, L"");
            EnableWindow(vddInstallBtn, TRUE);
            EnableWindow(vddCancelBtn, TRUE);
            ShowWindow(vddInstallBtn, SW_SHOWNA);
            ShowWindow(vddCancelBtn, SW_SHOWNA);
            InvalidateRect(vddWindow, nullptr, FALSE);
            UpdateWindow(vddWindow);
        }
        if (res && !res->cancelled) {
            auto body = tv::i18n::format(T(tv::i18n::Key::VddFailedBodyFmt), L"{error}",
                                         tv::i18n::toWide(res->error));
            MessageBoxW(vddWindow ? vddWindow : window, body.c_str(), T(tv::i18n::Key::VddFailedTitle).c_str(),
                        MB_ICONWARNING);
        }
        return 0;
    }
    case triggerManualUpdateCheck:
        startUpdateCheck(true);
        return 0;
    case triggerSilentUpdateCheck:
        startUpdateCheck(false);
        return 0;
    case uiaActivateMsg: {
        activate(int(a));
        return 0;
    }
    case updateChecked: {
        std::unique_ptr<tv::updater::CheckResult> res((tv::updater::CheckResult *)b);
        updateCheckBusy = false;
        const bool manual = a != 0;
        const bool manualPending = dialogs.updateCheckManualPending;
        dialogs.updateCheckManualPending = false;
        if (!window || !IsWindow(w) || !res)
            return 0;
        if (!manual && manualPending) {
            startUpdateCheck(true);
            return 0;
        }
        if (!res->ok) {
            if (manual && model.updateState == "available") {
                promptAvailableUpdate();
                return 0;
            }
            if (manual) {
                auto body = tv::i18n::format(T(tv::i18n::Key::UpdateCheckFailedBodyFmt), L"{error}",
                                             tv::i18n::toWide(res->error));
                MessageBoxW(window, body.c_str(), T(tv::i18n::Key::UpdateCheckFailedTitle).c_str(), MB_ICONWARNING);
            }
            return 0;
        }
        if (res->updateAvailable) {
            if (!res->info.urls.empty() && !res->info.sha256.empty()) {
                dialogs.activeUpdateInfo = res->info;
            } else {
                dialogs.activeUpdateInfo.reset();
            }
            dialogs.activeUpdateCurrentVer = res->currentVersion;
            if (!dialogs.updateApplyBusy && model.updateState != "downloading" &&
                model.updateState != "verifying" && model.updateState != "installing") {
                model.updateState = "available";
                model.updateCurrent = res->currentVersion;
                model.updateAvailable = res->info.version;
                model.updateNotes = res->info.notes;
                render();
                if (manual) {
                    promptAvailableUpdate();
                }
            }
        } else {
            dialogs.activeUpdateInfo.reset();
            if (!dialogs.updateApplyBusy && model.updateState != "downloading" &&
                model.updateState != "verifying" && model.updateState != "installing" &&
                model.updateState != "idle") {
                model.updateState = "idle";
                model.updateAvailable.clear();
                model.updateNotes.clear();
                render();
            }
            if (manual) {
                auto body = tv::i18n::format(T(tv::i18n::Key::UpdateUpToDateBodyFmt), L"{version}",
                                             tv::i18n::toWide(res->currentVersion));
                MessageBoxW(window, body.c_str(), T(tv::i18n::Key::UpdateUpToDateTitle).c_str(), MB_ICONINFORMATION);
            }
        }
        return 0;
    }
    case updateStageMsg: {
        if (!window || !IsWindow(w))
            return 0;
        auto st = static_cast<tv::updater::ApplyStage>(a);
        if (st == tv::updater::ApplyStage::Downloading) {
            model.updateState = "downloading";
            if (b >= 0 && b <= 1000) model.updateProgress = double(b) / 1000.0;
        } else if (st == tv::updater::ApplyStage::Verifying) {
            model.updateState = "verifying";
            model.updateProgress = 1.0;
        } else {
            model.updateState = "installing";
            model.updateProgress = 1.0;
        }
        render();
        return 0;
    }
    case updateApplied: {
        std::unique_ptr<tv::updater::ApplyResult> res((tv::updater::ApplyResult *)b);
        updateApplyBusy = false;
        if (!window || !IsWindow(w))
            return 0;
        if (res && res->ok) {
            DestroyWindow(window);
            return 0;
        }
        model.updateState = "error";
        render();
        return 0;
    }
    case fetched: {
        std::unique_ptr<Snapshot> result((Snapshot *)b);
        busy = false;
        if (a)
            settingsBusy = false;
        if (!window || !IsWindow(w) || !result)
            return 0;
        apply(std::move(*result));
        if (pending)
            refresh();
        return 0;
    }
    case directToggleStepDone: {
        std::unique_ptr<std::wstring> err((std::wstring *)b);
        directToggleInFlight = false;
        if (!window || !IsWindow(w))
            return 0;
        if (desiredDirectEnabled.has_value()) {
            pumpDirectToggleQueue();
        } else {
            if (err && !err->empty()) {
                model.directError = *err;
                render();
            }
            refresh();
        }
        return 0;
    }
    case directDone: {
        std::unique_ptr<std::wstring> err((std::wstring *)b);
        portApplying = false;
        if (!window || !IsWindow(w))
            return 0;
        if (err && !err->empty()) {
            MessageBoxW(window, err->c_str(), T(tv::i18n::Key::AppTitle).c_str(), MB_ICONWARNING);
        }
        refresh();
        return 0;
    }
    case serviceDone: {
        serviceBusy = false;
        if (!window || !IsWindow(w))
            return 0;
        bool enabling = a != 0;
        DWORD err = DWORD(b);
        if (err == 0) {
            wchar_t selfPath[MAX_PATH]{};
            GetModuleFileNameW(nullptr, selfPath, MAX_PATH);
            auto hostExe = tv::fs::join(tv::fs::parentPath(selfPath), L"TailRemote.exe");
            if (tv::fs::exists(hostExe))
                ShellExecuteW(nullptr, L"open", hostExe.c_str(), L"--tray", nullptr, SW_SHOWNORMAL);
        }
        model.remoteUnlock = serviceInstalled();
        render();
        if (err != 0 && err != ERROR_CANCELLED) {
            MessageBoxW(window,
                        T(enabling ? tv::i18n::Key::ErrEnableRemoteUnlock : tv::i18n::Key::ErrDisableRemoteUnlock)
                            .c_str(),
                        T(tv::i18n::Key::AppTitle).c_str(), MB_ICONWARNING);
        }
        refresh();
        return 0;
    }
    }
    return DefWindowProcW(w, msg, a, b);
}

} // namespace panel_ui
