#include "desktop.h"
#include "utils.h"
#include <commdlg.h>
#include <dwmapi.h>
#include "resource.h"
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Media.h>
#include <SystemMediaTransportControlsInterop.h>
#include <algorithm>
#include <cctype>
#include <cwchar>
#include <cwctype>
#include <string>

namespace {
using namespace winrt::Windows::Media;
using Value = flutter::EncodableValue;
using Channel = flutter::MethodChannel<Value>;
constexpr UINT kTray = WM_APP + 71;
constexpr UINT kButton = WM_APP + 72;
NOTIFYICONDATAW tray{};
bool added = false;
bool closeToTray = false;
bool trayTurkish = PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_TURKISH;
bool fullscreen = false;
WINDOWPLACEMENT previous{};
LONG_PTR previousStyle = 0;

void ApplyWindowTheme(HWND window, bool isDark, int bgR, int bgG, int bgB,
                      int textR, int textG, int textB) {
  if (!window) return;
  const BOOL dark = isDark ? TRUE : FALSE;
  const COLORREF caption = RGB(bgR, bgG, bgB);
  const COLORREF text = RGB(textR, textG, textB);
  // 20 = DWMWA_USE_IMMERSIVE_DARK_MODE, 35 = DWMWA_CAPTION_COLOR, 36 = DWMWA_TEXT_COLOR.
  DwmSetWindowAttribute(window, 20, &dark, sizeof(dark));
  DwmSetWindowAttribute(window, 35, &caption, sizeof(caption));
  DwmSetWindowAttribute(window, 36, &text, sizeof(text));
}

void ToggleFullscreen(HWND window) {
  constexpr UINT flags = SWP_FRAMECHANGED | SWP_NOOWNERZORDER | SWP_NOZORDER;
  if (!fullscreen) {
    MONITORINFO monitor{};
    monitor.cbSize = sizeof(monitor);
    previous.length = sizeof(previous);
    if (!GetWindowPlacement(window, &previous) ||
        !GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor)) return;
    previousStyle = GetWindowLongPtrW(window, GWL_STYLE);
    SetWindowLongPtrW(window, GWL_STYLE, previousStyle & ~static_cast<LONG_PTR>(WS_OVERLAPPEDWINDOW));
    const auto& r = monitor.rcMonitor;
    SetWindowPos(window, nullptr, r.left, r.top, r.right - r.left, r.bottom - r.top, flags);
  } else {
    SetWindowLongPtrW(window, GWL_STYLE, previousStyle);
    SetWindowPlacement(window, &previous);
    SetWindowPos(window, nullptr, 0, 0, 0, 0, flags | SWP_NOMOVE | SWP_NOSIZE);
  }
  fullscreen = !fullscreen;
}

std::unique_ptr<Channel> channel;
std::unique_ptr<Channel> external_audio_channel;
std::string pending_external_audio;
bool external_audio_ready = false;
SystemMediaTransportControls controls{nullptr};
winrt::event_token buttonSubscription{};

std::optional<std::wstring> ParseExternalAudioCopyData(const COPYDATASTRUCT* cds) {
  if (!cds || cds->dwData != kLirveloOpenExternalAudioCopyData || !cds->lpData) {
    return std::nullopt;
  }
  constexpr DWORD kMinBytes = static_cast<DWORD>(sizeof(wchar_t) * 2);
  constexpr DWORD kMaxBytes =
      static_cast<DWORD>((kMaxExternalAudioPathChars + 1) * sizeof(wchar_t));
  if (cds->cbData < kMinBytes || cds->cbData > kMaxBytes ||
      (cds->cbData % sizeof(wchar_t)) != 0) {
    return std::nullopt;
  }
  const size_t wchar_count = cds->cbData / sizeof(wchar_t);
  const auto* data = static_cast<const wchar_t*>(cds->lpData);
  if (data[wchar_count - 1] != L'\0') {
    return std::nullopt;
  }
  if (wcsnlen(data, wchar_count) != wchar_count - 1) {
    return std::nullopt;
  }
  std::wstring path(data, wchar_count - 1);
  if (!IsSupportedLocalAudioPathW(path)) {
    return std::nullopt;
  }
  return path;
}

void ShowPlayer(HWND window) {
  ShowWindow(window, IsIconic(window) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window);
}

void Dispatch(const char* action) {
  if (channel) channel->InvokeMethod(action, nullptr);
}

bool IsAllowedExternalUrl(const std::string& raw_url) {
  if (raw_url.empty() || raw_url.size() > 4096) return false;
  for (unsigned char ch : raw_url) {
    if (ch < 0x20 || ch == 0x7f || ch == '\\') return false;
  }
  constexpr const char kHttpsPrefix[] = "https://";
  if (raw_url.size() <= sizeof(kHttpsPrefix) - 1) return false;
  for (size_t i = 0; i < sizeof(kHttpsPrefix) - 1; ++i) {
    if (std::tolower(static_cast<unsigned char>(raw_url[i])) != kHttpsPrefix[i]) {
      return false;
    }
  }
  const size_t auth_start = sizeof(kHttpsPrefix) - 1;
  const size_t path_start = raw_url.find_first_of("/?#", auth_start);
  const std::string authority = path_start == std::string::npos
      ? raw_url.substr(auth_start)
      : raw_url.substr(auth_start, path_start - auth_start);
  if (authority.empty() ||
      authority.find('@') != std::string::npos ||
      authority.find(':') != std::string::npos) {
    return false;
  }
  std::string host = authority;
  std::transform(host.begin(), host.end(), host.begin(), [](unsigned char c) {
    return static_cast<char>(std::tolower(c));
  });

  if (path_start == std::string::npos || raw_url[path_start] != '/') {
    return false;
  }
  const size_t query_or_frag = raw_url.find_first_of("?#", path_start);
  const std::string path = query_or_frag == std::string::npos
      ? raw_url.substr(path_start)
      : raw_url.substr(path_start, query_or_frag - path_start);
  if (path.find("..") != std::string::npos) return false;

  if (host == "github.com") {
    return path == "/BoynuzluKitsune/Lirvelo" ||
           path == "/BoynuzluKitsune/Lirvelo/" ||
           path.rfind("/BoynuzluKitsune/Lirvelo/", 0) == 0 ||
           path == "/sponsors/BoynuzluKitsune" ||
           path == "/sponsors/BoynuzluKitsune/";
  }
  if (host == "buymeacoffee.com") {
    return path == "/kitsunerei" || path == "/kitsunerei/";
  }
  return false;
}

void HandleDesktopCall(const flutter::MethodCall<Value>& call,
                       std::unique_ptr<flutter::MethodResult<Value>> result) {
  if (call.method_name() == "fullscreen") {
    ToggleFullscreen(tray.hWnd);
    result->Success();
    return;
  }
  if (call.method_name() == "setCloseToTray" && call.arguments()) {
    if (const auto* enabled = std::get_if<bool>(call.arguments())) {
      closeToTray = *enabled;
    }
    result->Success();
    return;
  }
  if (call.method_name() == "setLanguage" && call.arguments()) {
    if (const auto* tr = std::get_if<bool>(call.arguments())) {
      trayTurkish = *tr;
    }
    result->Success();
    return;
  }
  if (call.method_name() == "setTheme" && call.arguments()) {
    const auto* args = std::get_if<flutter::EncodableList>(call.arguments());
    if (!args || args->size() != 7) {
      result->Error("invalid", "Expected 7 theme arguments");
      return;
    }
    const auto* isDark = std::get_if<bool>(&args->at(0));
    const auto* bgR = std::get_if<int>(&args->at(1));
    const auto* bgG = std::get_if<int>(&args->at(2));
    const auto* bgB = std::get_if<int>(&args->at(3));
    const auto* textR = std::get_if<int>(&args->at(4));
    const auto* textG = std::get_if<int>(&args->at(5));
    const auto* textB = std::get_if<int>(&args->at(6));
    if (isDark && bgR && bgG && bgB && textR && textG && textB) {
      ApplyWindowTheme(tray.hWnd, *isDark, *bgR, *bgG, *bgB, *textR, *textG, *textB);
    }
    result->Success();
    return;
  }
  if (call.method_name() == "revealInExplorer" && call.arguments()) {
    const auto* path = std::get_if<std::string>(call.arguments());
    if (path && !path->empty()) {
      const auto wpath = winrt::to_hstring(*path);
      if (GetFileAttributesW(wpath.c_str()) != INVALID_FILE_ATTRIBUTES) {
        const std::wstring arg = L"/select,\"" + std::wstring(wpath) + L"\"";
        ShellExecuteW(nullptr, L"open", L"explorer.exe", arg.c_str(), nullptr, SW_SHOWNORMAL);
      }
    }
    result->Success();
    return;
  }
  if (call.method_name() == "volumeId" && call.arguments()) {
    const auto* root = std::get_if<std::string>(call.arguments());
    wchar_t mount[MAX_PATH]{}, guid[MAX_PATH]{};
    if (root && GetVolumePathNameW(winrt::to_hstring(*root).c_str(), mount, MAX_PATH) &&
        GetVolumeNameForVolumeMountPointW(mount, guid, MAX_PATH)) {
      result->Success(Value(winrt::to_string(winrt::hstring(guid))));
    } else {
      result->Success();
    }
    return;
  }
  if (call.method_name() == "saveBackupFile") {
    std::wstring suggested = L"lirvelo_backup.json";
    if (call.arguments()) {
      if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
        const auto it = args->find(Value("suggestedName"));
        if (it != args->end()) {
          if (const auto* s = std::get_if<std::string>(&it->second);
              s && !s->empty() && s->size() <= 128) {
            const auto ws = winrt::to_hstring(*s);
            std::wstring candidate(ws.c_str());
            if (candidate.find_first_of(L"\\/:*?\"<>|") == std::wstring::npos) {
              suggested = candidate;
            }
          }
        }
      }
    }
    wchar_t file_buf[4096]{};
    wcsncpy_s(file_buf, suggested.c_str(), _TRUNCATE);
    OPENFILENAMEW ofn{};
    ofn.lStructSize = sizeof(ofn);
    ofn.hwndOwner = tray.hWnd;
    ofn.lpstrFilter = L"Lirvelo Backup (*.json)\0*.json\0All Files (*.*)\0*.*\0";
    ofn.lpstrFile = file_buf;
    ofn.nMaxFile = static_cast<DWORD>(std::size(file_buf));
    ofn.lpstrDefExt = L"json";
    ofn.Flags = OFN_OVERWRITEPROMPT | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
    if (GetSaveFileNameW(&ofn)) {
      result->Success(Value(Utf8FromUtf16(file_buf)));
    } else {
      result->Success();
    }
    return;
  }
  if (call.method_name() == "pickBackupFile") {
    wchar_t file_buf[4096]{};
    OPENFILENAMEW ofn{};
    ofn.lStructSize = sizeof(ofn);
    ofn.hwndOwner = tray.hWnd;
    ofn.lpstrFilter = L"Lirvelo Backup (*.json)\0*.json\0All Files (*.*)\0*.*\0";
    ofn.lpstrFile = file_buf;
    ofn.nMaxFile = static_cast<DWORD>(std::size(file_buf));
    ofn.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
    if (GetOpenFileNameW(&ofn)) {
      result->Success(Value(Utf8FromUtf16(file_buf)));
    } else {
      result->Success();
    }
    return;
  }
  if (call.method_name() == "openExternalUrl" && call.arguments()) {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    std::string url;
    if (args) {
      const auto it = args->find(Value("url"));
      if (it != args->end()) {
        if (const auto* s = std::get_if<std::string>(&it->second)) {
          url = *s;
        }
      }
    }
    if (!IsAllowedExternalUrl(url)) {
      result->Error("invalid_url", "URL is not in Lirvelo's HTTPS allowlist");
      return;
    }
    const auto wide = winrt::to_hstring(url);
    const HINSTANCE shell_res = ShellExecuteW(
        nullptr, L"open", wide.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    if (reinterpret_cast<INT_PTR>(shell_res) > 32) {
      result->Success(Value(true));
    } else {
      result->Error("launch_failed", "Failed to open external URL");
    }
    return;
  }
  if (call.method_name() != "update" || !call.arguments()) {
    result->NotImplemented();
    return;
  }
  const auto* data = std::get_if<flutter::EncodableList>(call.arguments());
  if (!data || data->size() != 3) {
    result->Error("invalid", "Expected title, artist and playing");
    return;
  }
  if (controls) {
    try {
      const auto& title = std::get<std::string>(data->at(0));
      controls.IsEnabled(!title.empty());
      auto updater = controls.DisplayUpdater();
      updater.Type(MediaPlaybackType::Music);
      updater.MusicProperties().Title(winrt::to_hstring(title));
      updater.MusicProperties().Artist(winrt::to_hstring(std::get<std::string>(data->at(1))));
      updater.Update();
      controls.PlaybackStatus(std::get<bool>(data->at(2))
          ? MediaPlaybackStatus::Playing : MediaPlaybackStatus::Paused);
    } catch (...) {
      OutputDebugStringW(L"Lirvelo: media controls unavailable.");
    }
  }
  result->Success();
}
}  // namespace

void StartDesktop(HWND window, flutter::BinaryMessenger* messenger) {
  ApplyWindowTheme(window, true, 11, 17, 22, 237, 246, 252);
  WINDOWPLACEMENT saved{};
  DWORD size = sizeof(saved);
  if (RegGetValueW(HKEY_CURRENT_USER, L"Software\\Lirvelo", L"Placement",
                   RRF_RT_REG_BINARY, nullptr, &saved, &size) == ERROR_SUCCESS &&
      size == sizeof(saved) && saved.length == sizeof(saved) &&
      MonitorFromRect(&saved.rcNormalPosition, MONITOR_DEFAULTTONULL)) {
    saved.showCmd = saved.showCmd == SW_SHOWMAXIMIZED ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL;
    SetWindowPlacement(window, &saved);
  }
  channel = std::make_unique<Channel>(messenger, "com.lirvelo.app/desktop",
                                     &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(HandleDesktopCall);
  external_audio_channel = std::make_unique<Channel>(
      messenger, "com.lirvelo.app/external_audio",
      &flutter::StandardMethodCodec::GetInstance());
  external_audio_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<Value>& call,
         std::unique_ptr<flutter::MethodResult<Value>> result) {
        if (call.method_name() == "take") {
          external_audio_ready = true;
          if (!pending_external_audio.empty()) {
            const std::string path = std::move(pending_external_audio);
            pending_external_audio.clear();
            flutter::EncodableMap payload;
            payload[Value("source")] = Value(path);
            result->Success(Value(payload));
            return;
          }
          result->Success();
          return;
        }
        result->NotImplemented();
      });
  tray.cbSize = sizeof(tray);
  tray.hWnd = window;
  DragAcceptFiles(window, TRUE);
  tray.uID = 1;
  tray.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  tray.uCallbackMessage = kTray;
  tray.hIcon = static_cast<HICON>(LoadImageW(
      GetModuleHandleW(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON),
      LR_DEFAULTCOLOR));
  wcscpy_s(tray.szTip, L"Lirvelo");
  added = Shell_NotifyIconW(NIM_ADD, &tray) != FALSE;
  try {
    auto factory = winrt::get_activation_factory<SystemMediaTransportControls,
                                                 ISystemMediaTransportControlsInterop>();
    winrt::check_hresult(factory->GetForWindow(window, winrt::guid_of<SystemMediaTransportControls>(),
                                              winrt::put_abi(controls)));
    controls.IsPlayEnabled(true);
    controls.IsPauseEnabled(true);
    controls.IsPreviousEnabled(true);
    controls.IsNextEnabled(true);
    buttonSubscription = controls.ButtonPressed([window](auto const&, auto const& args) {
      PostMessageW(window, kButton, static_cast<WPARAM>(args.Button()), 0);
    });
  } catch (...) {
    controls = nullptr;
  }
}

void StopDesktop() {
  WINDOWPLACEMENT saved{};
  saved.length = sizeof(saved);
  if (tray.hWnd && GetWindowPlacement(tray.hWnd, &saved)) {
    if (fullscreen) saved = previous;
    RegSetKeyValueW(HKEY_CURRENT_USER, L"Software\\Lirvelo", L"Placement",
                    REG_BINARY, &saved, sizeof(saved));
  }
  if (added) Shell_NotifyIconW(NIM_DELETE, &tray);
  added = false;
  if (controls) {
    controls.ButtonPressed(buttonSubscription);
    controls = nullptr;
  }
  if (channel) channel->SetMethodCallHandler(nullptr);
  channel.reset();
  if (external_audio_channel) {
    external_audio_channel->SetMethodCallHandler(nullptr);
  }
  external_audio_channel.reset();
  pending_external_audio.clear();
  external_audio_ready = false;
}

bool IsSupportedLocalAudioPathW(const std::wstring& path) {
  if (path.empty() || path.size() > kMaxExternalAudioPathChars) return false;
  for (wchar_t ch : path) {
    if (ch < 0x20) return false;
  }
  if (path.find(L"://") != std::wstring::npos ||
      path.rfind(L"\\\\", 0) == 0 ||
      path.rfind(L"//", 0) == 0) {
    return false;
  }
  const size_t slash = path.find_last_of(L"\\/");
  const size_t dot = path.find_last_of(L'.');
  if (dot == std::wstring::npos || (slash != std::wstring::npos && dot <= slash)) {
    return false;
  }
  std::wstring ext = path.substr(dot);
  std::transform(ext.begin(), ext.end(), ext.begin(), [](wchar_t ch) {
    return static_cast<wchar_t>(std::towlower(ch));
  });
  static constexpr const wchar_t* kAllowedExts[] = {
      L".mp3", L".wav", L".m4a", L".aac", L".ogg",
      L".opus", L".flac", L".aiff", L".wv",
  };
  bool allowed = false;
  for (const wchar_t* cand : kAllowedExts) {
    if (ext == cand) {
      allowed = true;
      break;
    }
  }
  if (!allowed) return false;
  const DWORD attrs = GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

std::optional<LRESULT> DesktopMessage(HWND window, UINT message, WPARAM w, LPARAM l) {
  if (message == WM_COPYDATA) {
    const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(l);
    if (cds != nullptr && cds->dwData == kLirveloOpenExternalAudioCopyData) {
      if (auto parsed = ParseExternalAudioCopyData(cds)) {
        ShowPlayer(window);
        const std::string utf8 = Utf8FromUtf16(parsed->c_str());
        if (!utf8.empty()) {
          if (external_audio_channel && external_audio_ready) {
            external_audio_channel->InvokeMethod(
                "open", std::make_unique<Value>(utf8));
          } else {
            pending_external_audio = utf8;
          }
        }
      }
      return TRUE;
    }
    return std::nullopt;
  }
  static const UINT taskbar = RegisterWindowMessageW(L"TaskbarCreated");
  if (message == taskbar && tray.hWnd == window) {
    added = Shell_NotifyIconW(NIM_ADD, &tray) != FALSE;
    if (!added) ShowPlayer(window);
  }
  if (message == WM_DROPFILES) {
    auto drop = reinterpret_cast<HDROP>(w);
    const UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    flutter::EncodableList folders;
    for (UINT i = 0; i < count; ++i) {
      const UINT length = DragQueryFileW(drop, i, nullptr, 0);
      std::wstring path(length + 1, L'\0');
      if (DragQueryFileW(drop, i, path.data(), length + 1)) {
        path.resize(length);
        const auto attributes = GetFileAttributesW(path.c_str());
        if (attributes != INVALID_FILE_ATTRIBUTES) {
          if (attributes & FILE_ATTRIBUTE_DIRECTORY) {
            folders.emplace_back(winrt::to_string(winrt::hstring(path)));
          } else {
            const auto slash = path.find_last_of(L"\\/");
            if (slash != std::wstring::npos && slash > 0) {
              folders.emplace_back(winrt::to_string(winrt::hstring(path.substr(0, slash))));
            }
          }
        }
      }
    }
    DragFinish(drop);
    if (channel && !folders.empty()) {
      channel->InvokeMethod("folders", std::make_unique<Value>(folders));
    }
    return 0;
  }
  if (message == WM_GETMINMAXINFO) {
    auto bounds = reinterpret_cast<MINMAXINFO*>(l);
    const auto dpi = GetDpiForWindow(window);
    bounds->ptMinTrackSize = {MulDiv(800, dpi, 96), MulDiv(540, dpi, 96)};
    return 0;
  }
  if (message == WM_CLOSE && closeToTray && added) {
    ShowWindow(window, SW_HIDE);
    return 0;
  }
  if (message == kButton) {
    switch (static_cast<SystemMediaTransportControlsButton>(w)) {
      case SystemMediaTransportControlsButton::Play: Dispatch("play"); break;
      case SystemMediaTransportControlsButton::Pause: Dispatch("pause"); break;
      case SystemMediaTransportControlsButton::Previous: Dispatch("previous"); break;
      case SystemMediaTransportControlsButton::Next: Dispatch("next"); break;
      default: break;
    }
    return 0;
  }
  if (message != kTray) return std::nullopt;
  if (l == WM_LBUTTONUP) ShowPlayer(window);
  if (l == WM_RBUTTONUP) {
    POINT pt{};
    GetCursorPos(&pt);
    HMENU menu = CreatePopupMenu();
    AppendMenuW(menu, MF_STRING, 1, trayTurkish ? L"Lirvelo'yu A\u00e7" : L"Open Lirvelo");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 2, trayTurkish ? L"Oynat / Duraklat" : L"Play / Pause");
    AppendMenuW(menu, MF_STRING, 5, trayTurkish ? L"\u00d6nceki" : L"Previous");
    AppendMenuW(menu, MF_STRING, 3, trayTurkish ? L"Sonraki" : L"Next");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, 4, trayTurkish ? L"\u00c7\u0131k\u0131\u015f" : L"Exit");
    SetForegroundWindow(window);
    const int action = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON,
                                      pt.x, pt.y, 0, window, nullptr);
    DestroyMenu(menu);
    if (action == 1) ShowPlayer(window);
    if (action == 2) Dispatch("toggle");
    if (action == 3) Dispatch("next");
    if (action == 5) Dispatch("previous");
    if (action == 4) DestroyWindow(window);
  }
  return 0;
}
