#include <algorithm>
#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <windows.h>

#include "desktop.h"
#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  ::SetCurrentProcessExplicitAppUserModelID(L"BoynuzluKitsune.Lirvelo");

  HANDLE instance_mutex = ::CreateMutexW(
      nullptr, TRUE, L"Local\\BoynuzluKitsune.Lirvelo.SingleInstance");
  if (instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = ::FindWindowW(L"LIRVELO_DESKTOP_WINDOW", L"Lirvelo");
    if (existing != nullptr) {
      int argc = 0;
      wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
      if (argv != nullptr) {
        if (argc > 1 && argv[1] != nullptr) {
          std::wstring full_path(kMaxExternalAudioPathChars + 1, L'\0');
          const DWORD len = ::GetFullPathNameW(
              argv[1], static_cast<DWORD>(full_path.size()), full_path.data(),
              nullptr);
          if (len > 0 && len <= kMaxExternalAudioPathChars) {
            full_path.resize(len);
            if (IsSupportedLocalAudioPathW(full_path)) {
              COPYDATASTRUCT cds{};
              cds.dwData = kLirveloOpenExternalAudioCopyData;
              cds.cbData =
                  static_cast<DWORD>((full_path.size() + 1) * sizeof(wchar_t));
              cds.lpData = const_cast<wchar_t*>(full_path.c_str());
              DWORD_PTR result = 0;
              ::SendMessageTimeoutW(existing, WM_COPYDATA, 0,
                                    reinterpret_cast<LPARAM>(&cds),
                                    SMTO_ABORTIFHUNG | SMTO_BLOCK, 3000,
                                    &result);
            }
          }
        }
        ::LocalFree(argv);
      }
      ::ShowWindow(existing, ::IsIconic(existing) ? SW_RESTORE : SW_SHOW);
      ::SetForegroundWindow(existing);
    }
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  RECT work_area{};
  ::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work_area, 0);
  HDC screen_dc = ::GetDC(nullptr);
  const int raw_dpi = screen_dc ? ::GetDeviceCaps(screen_dc, LOGPIXELSX) : 96;
  if (screen_dc) {
    ::ReleaseDC(nullptr, screen_dc);
  }
  const int dpi = raw_dpi > 0 ? raw_dpi : 96;
  const int work_left = ::MulDiv(work_area.left, 96, dpi);
  const int work_top = ::MulDiv(work_area.top, 96, dpi);
  const int work_width = ::MulDiv(work_area.right - work_area.left, 96, dpi);
  const int work_height = ::MulDiv(work_area.bottom - work_area.top, 96, dpi);
  const int initial_width = std::min(1320, std::max(800, work_width - 40));
  const int initial_height = std::min(820, std::max(540, work_height - 40));
  const int origin_x = work_width > initial_width
      ? work_left + (work_width - initial_width) / 2
      : work_left + 20;
  const int origin_y = work_height > initial_height
      ? work_top + (work_height - initial_height) / 2
      : work_top + 20;

  FlutterWindow window(project);
  Win32Window::Point origin(origin_x, origin_y);
  Win32Window::Size size(initial_width, initial_height);
  if (!window.Create(L"Lirvelo", origin, size)) {
    if (instance_mutex != nullptr) {
      ::CloseHandle(instance_mutex);
    }
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (instance_mutex != nullptr) {
    ::CloseHandle(instance_mutex);
  }
  return EXIT_SUCCESS;
}
