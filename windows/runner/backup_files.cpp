#include "backup_files.h"

#include <commdlg.h>
#include <flutter/standard_method_codec.h>

#include <string>
#include <vector>

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;
using Result = flutter::MethodResult<EncodableValue>;

constexpr DWORD kBackupLimit = 32 * 1024 * 1024;

bool IsBackup(const std::wstring& path) {
  const size_t dot = path.rfind(L'.');
  return dot != std::wstring::npos && _wcsicmp(path.c_str() + dot, L".vbackup") == 0;
}

void PickPath(HWND owner, bool save, std::wstring* path, Result* result) {
  std::vector<wchar_t> filename(32768, L'\0');
  if (save) {
    SYSTEMTIME now{};
    GetLocalTime(&now);
    swprintf_s(filename.data(), filename.size(), L"秘箱-%04u%02u%02u-%02u%02u%02u.vbackup",
               static_cast<unsigned>(now.wYear), static_cast<unsigned>(now.wMonth),
               static_cast<unsigned>(now.wDay), static_cast<unsigned>(now.wHour),
               static_cast<unsigned>(now.wMinute), static_cast<unsigned>(now.wSecond));
  }
  OPENFILENAMEW dialog{};
  dialog.lStructSize = sizeof(dialog);
  dialog.hwndOwner = owner;
  dialog.lpstrFilter = L"秘箱加密备份 (*.vbackup)\0*.vbackup\0";
  dialog.lpstrTitle = save ? L"保存加密备份" : L"打开加密备份";
  dialog.lpstrDefExt = L"vbackup";
  dialog.lpstrFile = filename.data();
  dialog.nMaxFile = static_cast<DWORD>(filename.size());
  dialog.Flags = OFN_EXPLORER | OFN_NOCHANGEDIR | OFN_PATHMUSTEXIST |
                 (save ? OFN_OVERWRITEPROMPT : OFN_FILEMUSTEXIST);
  if (!(save ? GetSaveFileNameW(&dialog) : GetOpenFileNameW(&dialog))) {
    if (CommDlgExtendedError() != 0) {
      result->Error("file_picker", "无法打开文件选择器。");
    } else if (save) {
      result->Success(EncodableValue(false));
    } else {
      result->Success();
    }
    return;
  }
  if (!IsBackup(filename.data())) {
    result->Error("invalid_backup", "请选择 .vbackup 加密备份文件。");
    return;
  }
  *path = filename.data();
}

void ReadBackup(const std::wstring& path, Result* result) {
  HANDLE in = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr,
                          OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (in == INVALID_HANDLE_VALUE) {
    result->Error("backup_read", "无法打开所选备份。");
    return;
  }
  LARGE_INTEGER length{};
  if (!GetFileSizeEx(in, &length) || length.QuadPart <= 0 ||
      length.QuadPart > kBackupLimit) {
    CloseHandle(in);
    result->Error("backup_size", "请选择不超过 32 MB 的有效备份文件。");
    return;
  }
  std::string bytes(static_cast<size_t>(length.QuadPart), '\0');
  const DWORD size = static_cast<DWORD>(bytes.size());
  DWORD read = 0;
  const BOOL ok = ReadFile(in, bytes.data(), size, &read, nullptr);
  CloseHandle(in);
  if (!ok || size != read ||
      !MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, bytes.data(),
                           static_cast<int>(size), nullptr, 0)) {
    result->Error("invalid_backup", "无法读取加密备份内容。");
    return;
  }
  result->Success(EncodableValue(std::move(bytes)));
}

bool WriteBackup(const std::wstring& path, const std::string& bytes) {
  GUID id{};
  wchar_t suffix[40]{};
  if (FAILED(CoCreateGuid(&id)) || !StringFromGUID2(id, suffix, 40)) return false;
  const std::wstring temp = path + suffix + L".tmp";
  HANDLE out = CreateFileW(temp.c_str(), GENERIC_WRITE, 0, nullptr,
                           CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (out == INVALID_HANDLE_VALUE) return false;
  DWORD written = 0;
  const DWORD size = static_cast<DWORD>(bytes.size());
  const bool ok = WriteFile(out, bytes.data(), size, &written, nullptr) &&
                  written == size && FlushFileBuffers(out);
  CloseHandle(out);
  if (ok && MoveFileExW(temp.c_str(), path.c_str(),
                        MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
    return true;
  }
  DeleteFileW(temp.c_str());
  return false;
}
}  // namespace

void RegisterBackupFiles(flutter::BinaryMessenger* messenger, HWND owner) {
  flutter::MethodChannel<EncodableValue>(
      messenger, "vault/windows-files", &flutter::StandardMethodCodec::GetInstance())
      .SetMethodCallHandler([owner](const auto& call, auto result) {
        const bool save = call.method_name() == "backupExport";
        if (!save && call.method_name() != "backupPick") {
          result->NotImplemented();
          return;
        }
        const std::string* payload = nullptr;
        if (save) {
          const auto* args = std::get_if<EncodableMap>(call.arguments());
          if (args) {
            auto it = args->find(EncodableValue("payload"));
            if (it != args->end()) payload = std::get_if<std::string>(&it->second);
          }
          if (!payload || payload->empty() || payload->size() > kBackupLimit) {
            result->Error("invalid_backup", "备份为空或超过 32 MB。");
            return;
          }
        }
        std::wstring path;
        PickPath(owner, save, &path, result.get());
        if (path.empty()) return;
        if (!save) {
          ReadBackup(path, result.get());
        } else if (WriteBackup(path, *payload)) {
          result->Success(EncodableValue(true));
        } else {
          result->Error("backup_write", "无法保存到所选位置。");
        }
      });
}
