#include "passwordless_key.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <wincred.h>

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace {
using flutter::EncodableValue;
using Result = flutter::MethodResult<EncodableValue>;
using KeyBytes = std::vector<uint8_t>;

constexpr DWORD kKeySize = 32;
constexpr wchar_t kTarget[] = L"org.example.mixiang/passwordless.v1";

void Save(const EncodableValue* arguments, Result* result) {
  const auto* key = std::get_if<KeyBytes>(arguments);
  if (!key || key->size() != kKeySize) {
    result->Error("invalid_key", "免密解锁密钥无效。");
    return;
  }

  // Credential Manager scopes this item to the current Windows user. Local
  // machine persistence keeps it available across logins without roaming.
  std::wstring target(kTarget);
  wchar_t user[] = L"Mixiang";
  BYTE bytes[kKeySize];
  std::memcpy(bytes, key->data(), kKeySize);
  CREDENTIALW credential{};
  credential.Type = CRED_TYPE_GENERIC;
  credential.TargetName = target.data();
  credential.UserName = user;
  credential.Persist = CRED_PERSIST_LOCAL_MACHINE;
  credential.CredentialBlobSize = kKeySize;
  credential.CredentialBlob = bytes;
  const BOOL saved = CredWriteW(&credential, 0);
  SecureZeroMemory(bytes, kKeySize);
  if (saved) {
    result->Success();
  } else {
    result->Error("passwordless_save", "无法在本机保存免密解锁密钥。");
  }
}

void Read(Result* result) {
  PCREDENTIALW credential = nullptr;
  if (!CredReadW(kTarget, CRED_TYPE_GENERIC, 0, &credential)) {
    if (GetLastError() == ERROR_NOT_FOUND) {
      result->Success();
    } else {
      result->Error("passwordless_read", "无法读取本机免密解锁密钥。");
    }
    return;
  }
  auto* bytes = credential->CredentialBlob;
  if (!bytes || credential->CredentialBlobSize != kKeySize ||
      credential->Persist != CRED_PERSIST_LOCAL_MACHINE) {
    if (bytes) SecureZeroMemory(bytes, credential->CredentialBlobSize);
    CredFree(credential);
    result->Error("invalid_key", "本机免密解锁密钥无效，请使用主密码。");
    return;
  }
  EncodableValue value(KeyBytes(bytes, bytes + kKeySize));
  SecureZeroMemory(bytes, kKeySize);
  CredFree(credential);
  result->Success(value);
  SecureZeroMemory(std::get<KeyBytes>(value).data(), kKeySize);
}
}  // namespace

void RegisterPasswordlessKey(flutter::BinaryMessenger* messenger) {
  flutter::MethodChannel<EncodableValue>(
      messenger, "vault/windows", &flutter::StandardMethodCodec::GetInstance())
      .SetMethodCallHandler([](const auto& call, auto result) {
        if (call.method_name() == "passwordlessSave") {
          Save(call.arguments(), result.get());
        } else if (call.method_name() == "passwordlessRead") {
          Read(result.get());
        } else if (call.method_name() == "passwordlessClear") {
          if (CredDeleteW(kTarget, CRED_TYPE_GENERIC, 0) ||
              GetLastError() == ERROR_NOT_FOUND) {
            result->Success();
          } else {
            result->Error("passwordless_clear", "无法移除本机免密解锁密钥。");
          }
        } else {
          result->NotImplemented();
        }
      });
}
