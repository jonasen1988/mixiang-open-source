#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {
constexpr wchar_t kTitle[] = L"秘箱";

// The OS releases this exclusive handle on normal exit and after a crash.
// A file under the vault owner's profile also covers separate RDP sessions.
HANDLE OpenInstanceFile() {
  constexpr wchar_t variable[] = L"LOCALAPPDATA";
  const DWORD size = GetEnvironmentVariableW(variable, nullptr, 0);
  if (!size) return INVALID_HANDLE_VALUE;
  std::wstring path(size, L'\0');
  const DWORD length = GetEnvironmentVariableW(variable, path.data(), size);
  if (!length || length >= size) return INVALID_HANDLE_VALUE;
  path.resize(length);
  path += L"\\MixiangOpenSource";
  if (!CreateDirectoryW(path.c_str(), nullptr) &&
      GetLastError() != ERROR_ALREADY_EXISTS) {
    return INVALID_HANDLE_VALUE;
  }
  path += L"\\instance.lock";
  return CreateFileW(path.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                     OPEN_ALWAYS, FILE_ATTRIBUTE_HIDDEN, nullptr);
}
}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  const HANDLE instance_file = OpenInstanceFile();
  if (instance_file == INVALID_HANDLE_VALUE) {
    if (GetLastError() == ERROR_SHARING_VIOLATION) {
      if (HWND existing = FindWindowW(Win32Window::kClassName, kTitle)) {
        if (IsIconic(existing)) ShowWindow(existing, SW_RESTORE);
        SetForegroundWindow(existing);
      } else {
        MessageBoxW(nullptr, L"此 Windows 用户已经打开了秘箱。", kTitle, MB_OK);
      }
      return EXIT_SUCCESS;
    }
    MessageBoxW(nullptr, L"无法打开此用户的秘箱数据目录。", kTitle,
                MB_OK | MB_ICONERROR);
    return EXIT_FAILURE;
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

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(kTitle, origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  CloseHandle(instance_file);
  return EXIT_SUCCESS;
}
