#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <wtsapi32.h>
#include <optional>

#include "backup_files.h"
#include "flutter/generated_plugin_registrant.h"
#include "passwordless_key.h"

using flutter::EncodableValue;

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  cover_ = CreateWindowExW(WS_EX_NOACTIVATE, L"STATIC", nullptr,
                           WS_CHILD | SS_BLACKRECT, 0, 0, 0, 0, GetHandle(),
                           nullptr, GetModuleHandleW(nullptr), nullptr);
  if (!cover_) return false;
  auto messenger = flutter_controller_->engine()->messenger();
  const auto* codec = &flutter::StandardMethodCodec::GetInstance();
  lifecycle_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      messenger, "vault/lifecycle", codec);
  lifecycle_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "privacyReady") {
      privacy_ready_ = true;
      UpdatePrivacyCover();
      result->Success();
    } else if (call.method_name() == "isBackground") {
      result->Success(EncodableValue(background_));
    } else {
      result->NotImplemented();
    }
  });
  RegisterBackupFiles(messenger, GetHandle());
  RegisterPasswordlessKey(messenger);
  flutter::MethodChannel<EncodableValue>(messenger, "vault/accounts", codec)
      .SetMethodCallHandler([this](const auto& call, auto result) {
        if (call.method_name() == "copy") {
          const auto* text = std::get_if<std::string>(call.arguments());
          if (text && clipboard_.Copy(GetHandle(), *text)) {
            result->Success();
          } else {
            result->Error("clipboard_unavailable", "无法复制到剪贴板。");
          }
        } else if (call.method_name() == "permission" ||
                   call.method_name() == "reconcile") {
          result->Success(EncodableValue("unavailable"));
        } else {
          result->NotImplemented();
        }
      });
  WTSRegisterSessionNotification(GetHandle(), NOTIFY_FOR_THIS_SESSION);

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  lifecycle_.reset();
  cover_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::UpdatePrivacyCover() {
  if (!cover_) return;
  if (background_ || !privacy_ready_) {
    const RECT rect = GetClientArea();
    SetWindowPos(cover_, HWND_TOP, 0, 0, rect.right, rect.bottom,
                 SWP_SHOWWINDOW | SWP_NOACTIVATE);
    UpdateWindow(cover_);
  } else {
    ShowWindow(cover_, SW_HIDE);
  }
}

void FlutterWindow::UpdateVisibility() {
  const bool background =
      !active_ || minimized_ || session_locked_ || session_disconnected_;
  if (background == background_) return;
  background_ = background;
  if (background) privacy_ready_ = false;
  UpdatePrivacyCover();
  if (lifecycle_) {
    lifecycle_->InvokeMethod(background ? "background" : "foreground", nullptr);
  }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  switch (message) {
    case WM_ACTIVATEAPP:
      active_ = wparam != FALSE;
      UpdateVisibility();
      break;
    case WM_SIZE:
      minimized_ = wparam == SIZE_MINIMIZED;
      UpdateVisibility();
      UpdatePrivacyCover();
      break;
    case WM_WTSSESSION_CHANGE:
      if (wparam == WTS_SESSION_LOCK) session_locked_ = true;
      if (wparam == WTS_SESSION_UNLOCK) session_locked_ = false;
      if (wparam == WTS_REMOTE_DISCONNECT || wparam == WTS_CONSOLE_DISCONNECT)
        session_disconnected_ = true;
      if (wparam == WTS_REMOTE_CONNECT || wparam == WTS_CONSOLE_CONNECT)
        session_disconnected_ = false;
      UpdateVisibility();
      break;
    case WM_TIMER:
      if (wparam == SecureClipboard::kTimer) {
        clipboard_.ClearIfOwned(hwnd, true);
        return 0;
      }
      break;
    case WM_DESTROY:
      clipboard_.ClearIfOwned(hwnd, false);
      WTSUnRegisterSessionNotification(hwnd);
      break;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
