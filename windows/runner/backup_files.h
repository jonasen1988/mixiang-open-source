#ifndef RUNNER_BACKUP_FILES_H_
#define RUNNER_BACKUP_FILES_H_

#include <flutter/method_channel.h>
#include <windows.h>

void RegisterBackupFiles(flutter::BinaryMessenger* messenger, HWND owner);

#endif  // RUNNER_BACKUP_FILES_H_
