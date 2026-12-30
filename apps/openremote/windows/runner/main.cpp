// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

#include <algorithm>
#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {

constexpr wchar_t kInstanceProperty[] = L"OpenRemote.MainWindow";

// One main window per installed copy; test builds elsewhere stay independent.
std::wstring InstanceName() {
  wchar_t path[MAX_PATH * 4]{};
  ::GetModuleFileNameW(nullptr, path, ARRAYSIZE(path));
  ::CharLowerW(path);
  unsigned long long hash = 14695981039346656037ull;
  for (const wchar_t *c = path; *c; ++c) hash = (hash ^ *c) * 1099511628211ull;
  return L"Local\\OpenRemote-" + std::to_wstring(hash);
}

HANDLE InstanceTag(const std::wstring &name) {
  return reinterpret_cast<HANDLE>(static_cast<UINT_PTR>(::GlobalFindAtomW(name.c_str())));
}

bool ShowRunningInstance(const std::wstring &name) {
  const HANDLE tag = InstanceTag(name);
  if (!tag) return false;
  struct Search { HANDLE tag; HWND found; } search{tag, nullptr};
  ::EnumWindows([](HWND hwnd, LPARAM data) -> BOOL {
    auto *s = reinterpret_cast<Search *>(data);
    if (::GetPropW(hwnd, kInstanceProperty) != s->tag) return TRUE;
    s->found = hwnd;
    return FALSE;
  }, reinterpret_cast<LPARAM>(&search));
  if (!search.found) return false;
  DWORD pid = 0;
  ::GetWindowThreadProcessId(search.found, &pid);
  ::AllowSetForegroundWindow(pid);
  return ::PostMessageW(search.found, ::RegisterWindowMessageW(L"OpenRemote.ShowMainWindow"), 0, 0) != FALSE;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  std::vector<std::string> command_line_arguments = GetCommandLineArguments();
  const bool session_window = !command_line_arguments.empty() &&
                              command_line_arguments.front() == "--session-window";
  const bool login_launch = command_line_arguments.size() == 1 &&
                            command_line_arguments.front() == "--launch-at-login";
  const std::wstring instance_name = InstanceName();
  // Keep ownership until process exit, including engine teardown.
  HANDLE instance_mutex = nullptr;
  ATOM instance_atom = 0;
  if (!session_window) {
    // A hidden window answers a second launch by coming back. While the
    // previous copy is still closing there is none, so wait for its exit.
    instance_mutex = ::CreateMutexW(nullptr, FALSE, instance_name.c_str());
    for (int i = 0; ; ++i) {
      if (instance_mutex) {
        const DWORD wait = ::WaitForSingleObject(instance_mutex, 0);
        if (wait == WAIT_OBJECT_0 || wait == WAIT_ABANDONED) break;
        if (wait != WAIT_TIMEOUT) return EXIT_FAILURE;
      } else if (::GetLastError() != ERROR_ACCESS_DENIED) {
        return EXIT_FAILURE;
      }
      // A delayed Run entry must not bring a manually hidden window back.
      if (login_launch || ShowRunningInstance(instance_name)) return EXIT_SUCCESS;
      // A slow startup must not turn the timeout into a second main window.
      if (i == 50) return EXIT_FAILURE;
      ::Sleep(200);
      if (!instance_mutex) instance_mutex = ::CreateMutexW(nullptr, FALSE, instance_name.c_str());
    }
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!session_window && !::AttachConsole(ATTACH_PARENT_PROCESS) &&
      ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, !session_window && !login_launch);
  // 844 x 574 visible logical pixels plus the invisible resize borders, shrunk
  // to fit the work area, centred.
  RECT work{};
  ::SystemParametersInfo(SPI_GETWORKAREA, 0, &work, 0);
  const double scale = ::GetDpiForSystem() / 96.0;
  const int work_w = static_cast<int>((work.right - work.left) / scale);
  const int work_h = static_cast<int>((work.bottom - work.top) / scale);
  const int width = std::min(860, work_w - 40);
  const int height = std::min(582, work_h - 24);
  Win32Window::Point origin(static_cast<int>(work.left / scale) + (work_w - width) / 2,
                            static_cast<int>(work.top / scale) + (work_h - height) / 2);
  Win32Window::Size size(width, height);
  const bool zh_ui = PRIMARYLANGID(::GetUserDefaultUILanguage()) == LANG_CHINESE;
  if (!window.Create(zh_ui ? L"\u5f00\u6e90\u8fdc\u63a7" : L"Open Remote", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);
  if (!session_window) {
    instance_atom = ::GlobalAddAtomW(instance_name.c_str());
    ::SetPropW(window.GetHandle(), kInstanceProperty, InstanceTag(instance_name));
    // A copy running as administrator still answers a normal launch.
    ::ChangeWindowMessageFilterEx(window.GetHandle(),
        ::RegisterWindowMessageW(L"OpenRemote.ShowMainWindow"), MSGFLT_ALLOW, nullptr);
    // Only the main window owns a tray icon. At this point Flutter's child
    // view has its final top-level owner and the plugin is listening.
    const auto ready = ::RegisterWindowMessageW(L"OpenRemote.MainWindowReady");
    if (!::SendMessageW(window.GetHandle(), ready, 0, 0) && login_launch) {
      ::ShowWindow(window.GetHandle(), SW_SHOWMINNOACTIVE);
    }
  }

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  if (instance_atom) ::GlobalDeleteAtom(instance_atom);
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
