#pragma once
#include <string>
#include <string_view>
#include <vector>

namespace tv::i18n {

struct LanguageOption {
    const char* code;       // "system", "en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es", "pt"
    const wchar_t* label;   // Native display name (for "system", use localized followSystem label)
};

enum class Key {
    AppTitle,
    TrayOpen,
    TrayUpdateAvailableFmt,
    TrayQuit,
    StatusStarting,
    StatusOffline,
    StatusNoDisplay,
    StatusReady,
    StatusConnectedFmt,
    SectionShareThisPc,
    BtnCopyLink,
    BtnCopied,
    DirectCardTitle,
    DirectSubtitleInactive,
    DirectSubtitleActive,
    DirectPortTooltip,
    DirectPortPopoverTitle,
    DirectPortHint,
    DirectApplyBtn,
    DirectRotateTooltip,
    DirectInvalidPort,
    RemoteUnlockLabel,
    RemoteUnlockTooltip,
    LaunchAtLoginLabel,
    UpdateCheckMenu,
    UpdateAvailableTitle,
    UpdateUpToDateTitle,
    UpdateUpToDateBodyFmt,
    UpdateDownloading,
    UpdateVerifying,
    UpdateInstalling,
    UpdateNowBtn,
    UpdateLaterBtn,
    VddDialogTitle,
    VddDialogBody,
    VddInstallBtn,
    VddCancelBtn,
    VddDownloading,
    VddVerifying,
    VddInstalling,
    InstSubtitle,
    InstRemoteUnlockOpt,
    InstDesktopShortcutOpt,
    InstChangeFolder,
    InstPrivacyLink,
    InstInstallBtn,
    InstInstalling,
    InstDoneTitle,
    InstOpenBtn,
    InstUninstallTitle,
    InstUninstallBody,
    InstUninstallBtn,
    InstUninstalling,
    InstUninstallDone,
    InstCloseBtn,
    AiCopyBtn,
    AiCopiedBtn,
    SettingsTabBasic,
    SettingsTabSystem,
    SettingsTabNetwork,
    SettingsType,
    SettingsIp,
    SettingsPort,
    SettingsStatus,
    SettingsButton,
    DirectTokenTitle,
    DirectTokenRotate,
    DirectStatusNoInterface,
    ErrClipboardBusy,
    ErrUpdateLogin,
    ErrEnableRemoteUnlock,
    ErrDisableRemoteUnlock,
    UpdateCheckFailedTitle,
    UpdateCheckFailedBodyFmt,
    VddFailedTitle,
    VddFailedBodyFmt,
    AiDirectFailed,

    Count
};

// Returns all 9 selector options: "system" followed by the 8 supported languages.
const std::vector<LanguageOption>& allOptions();

// Returns true if code is one of the 8 concrete language codes ("en", "zh-Hans", ...).
bool isSupportedLanguage(std::string_view code);

// Normalizes a saved preference ("system" or one of the 8 codes). Unknown values fall back to "system".
std::string normalizePreference(std::string_view pref);

// Detects the Windows UI language and maps it to one of the 8 concrete codes (fallback "en").
std::string detectSystemLanguage();

// Resolves a preference ("system" or concrete code) into one of the 8 concrete codes. Never returns "system".
std::string resolveLanguage(std::string_view pref);

// Looks up a localized wide string for the given concrete (or preference) language code.
std::wstring tr(std::string_view lang, Key key);

// Replaces {token} in template string with replacement value.
std::wstring format(std::wstring tmpl, std::wstring_view token, std::wstring_view value);

// UTF-8 / UTF-16 helpers
std::wstring toWide(std::string_view utf8);
std::string toUtf8(std::wstring_view wide);

} // namespace tv::i18n
