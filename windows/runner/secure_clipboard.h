#ifndef RUNNER_SECURE_CLIPBOARD_H_
#define RUNNER_SECURE_CLIPBOARD_H_

#include <windows.h>

#include <string>

// Track the clipboard sequence, not an extra plaintext copy of the password.
class SecureClipboard {
 public:
  static constexpr UINT_PTR kTimer = 0x4D584342;
  bool Copy(HWND window, const std::string& text);
  void ClearIfOwned(HWND window, bool retry);

 private:
  DWORD sequence_ = 0;
  bool pending_ = false;
};

#endif  // RUNNER_SECURE_CLIPBOARD_H_
