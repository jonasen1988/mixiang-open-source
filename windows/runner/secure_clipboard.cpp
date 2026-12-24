#include "secure_clipboard.h"

#include <climits>

bool SecureClipboard::Copy(HWND window, const std::string& text) {
  if (text.empty() || text.size() > INT_MAX || text.find('\0') != text.npos) {
    return false;
  }
  const int bytes = static_cast<int>(text.size());
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                         text.data(), bytes, nullptr, 0);
  if (!length) return false;
  const UINT exclude =
      RegisterClipboardFormatW(L"ExcludeClipboardContentFromMonitorProcessing");
  if (!exclude) return false;

  const SIZE_T size = (static_cast<SIZE_T>(length) + 1) * sizeof(wchar_t);
  HGLOBAL content = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, size);
  if (!content) return false;
  auto buffer = static_cast<wchar_t*>(GlobalLock(content));
  const bool converted = buffer &&
      MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), bytes,
                          buffer, length) == length;
  if (buffer) GlobalUnlock(content);
  HGLOBAL marker = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, sizeof(DWORD));
  bool copied = false;
  if (converted && marker && OpenClipboard(window)) {
    if (EmptyClipboard() && SetClipboardData(exclude, marker)) {
      marker = nullptr;  // The clipboard now owns the marker.
      if (SetClipboardData(CF_UNICODETEXT, content)) {
        content = nullptr;
        copied = SetTimer(window, kTimer, 60000, nullptr) != 0;
        if (!copied) EmptyClipboard();
      }
    }
    CloseClipboard();
  }
  if (marker) GlobalFree(marker);
  if (content) {
    if (void* memory = GlobalLock(content)) {
      SecureZeroMemory(memory, size);
      GlobalUnlock(content);
    }
    GlobalFree(content);
  }
  if (copied) {
    sequence_ = GetClipboardSequenceNumber();
    pending_ = true;
  }
  return copied;
}

void SecureClipboard::ClearIfOwned(HWND window, bool retry) {
  KillTimer(window, kTimer);
  if (!pending_) return;
  if (OpenClipboard(window)) {
    if (GetClipboardOwner() == window &&
        GetClipboardSequenceNumber() == sequence_) {
      EmptyClipboard();
    }
    CloseClipboard();
    pending_ = false;
  } else if (retry) {
    SetTimer(window, kTimer, 1000, nullptr);
  }
}
