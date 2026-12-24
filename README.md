# Mixiang (秘箱) · Personal password manager

**English** · [简体中文](README.zh-CN.md)

Mixiang keeps your passwords, one-time codes, renewal dates and notes in one encrypted vault. You can work offline on a single device or sync the same vault across iPhone, Mac, Windows and Android with a self-hosted Cloudflare Worker.

**Source available for noncommercial use only** · [License](#license) · [Features](#features) · [Platform support](#platform-support) · [Quick start](#quick-start) · [Releases](https://github.com/jonasen1988/mixiang-open-source/releases/latest) · [Self-hosting](server/cloudflare-sync/README.md) · [Developer guide](docs/开发文档.md)

The current source version is `1.18.0+61`. **The app interface is in Simplified Chinese.** No subscription is required. This edition includes an optional AI assistant and excludes person-to-person chat, its server and push notifications. You choose whether to configure sync, Qiniu backups or an AI provider. Third-party services may charge fees.

**[Download the Android APK](https://github.com/jonasen1988/mixiang-open-source/releases/download/v1.18.0/Mixiang-Android.apk)** · [All four platforms](https://github.com/jonasen1988/mixiang-open-source/releases/tag/v1.18.0) · [SHA-256 checksums](https://github.com/jonasen1988/mixiang-open-source/releases/download/v1.18.0/SHA256SUMS.txt)

> Android builds use a temporary signing key. If an update fails, export an encrypted backup from the installed app and verify that you can restore it before uninstalling. Uninstalling deletes local data.

## Features

- **Accounts and one-time codes** — Keep several logins for each service, generate TOTP codes and copy credentials. Find entries by name, Chinese characters, pinyin or initials. [Linked accounts](#linked-logins) show which sites depend on the same sign-in.
- **Assets and renewals** — Track domains, memberships and software licenses under the account that owns them. Link notes, review upcoming expirations and [set reminders](#advance-reminders) one or seven days ahead. Recording a renewal updates the date without making a payment.
- **Security and recovery** — Check for short or reused passwords locally, review password history and restore deleted records. When creating a vault, let the app generate a [recovery key](#creating-a-vault-and-saving-your-recovery-key) or enter your own.
- **[Notes](#notes)** — Organize text, checklists and recordings into folders. Protect individual notes or folders with separate passwords. Recording and on-device transcription depend on the device.
- **[Sync and backups](#cloudflare-sync)** — Edit offline and sync after reconnecting and unlocking. If Mixiang cannot merge edits safely, it keeps a conflict copy. Deletions sync too, so keep an independent encrypted backup.
- **[AI assistant](#ai-assistant)** — Connect your own model provider to ask which domains expire next month, then review and confirm a batch of reminders. The provider receives your question and the summaries needed to answer it.

## Platform support

| Feature | iPhone | Mac | Windows x64 | Android |
| --- | --- | --- | --- | --- |
| Accounts, passwords, TOTP, linked logins, assets and expiry list | ✓ | ✓ | ✓ | ✓ |
| Security checks, trash, password history, auto-lock and passwordless unlock | ✓ | ✓ | ✓ | ✓ |
| Notes, checklists, folders, separate passwords and AI assistant | ✓ | ✓ | ✓ | ✓ |
| Self-hosted Cloudflare Worker sync | ✓ | ✓ | ✓ | ✓ |
| iCloud sync and device management | ✓ | ✓ | — | — |
| Encrypted backup and restore in Settings | iCloud | iCloud | Local file | Local file |
| Qiniu backups | ✓ | ✓ | — | ✓ |
| TOTP setup | Key, URI, image, camera | Key, URI, image | Key, URI | Key, URI, image, camera |
| Biometrics and system expiry notifications | ✓ | ✓ | — | ✓ |
| Recording, playback and on-device transcription | ✓ | ✓ | — | [Device dependent](#android-features) |
| System AutoFill and expiry widget | ✓ | — | — | [Requires setup](#android-features) |
| App hiding | [Needs Apple approval, omitted from this TestFlight build](#app-store-and-testflight) | — | — | [Work profile or management rights](#hiding-apps-on-android) |

**Choosing a sync service** — Use a [self-hosted Worker](#cloudflare-sync) if you have a Windows or Android device. For iPhone and Mac, [iCloud](#using-multiple-devices) is also available. An Apple device can use one sync service at a time. Qiniu and local files provide backups for later restore.

<a name="商店版与-testflight"></a>

## App Store and TestFlight

Since December 24, 2026, iPhone and Mac builds for the App Store and TestFlight have used the public `main` branch. The former store branch has been retired.

The iPhone and Mac builds of `1.18.0 (61)` were built from [this commit](https://github.com/jonasen1988/mixiang-open-source/commit/9fcd519) and uploaded to TestFlight. Access and availability depend on Apple's distribution status.

GitHub Actions produces an unsigned iPhone package and an ad hoc signed Mac app. For store distribution, configure the registered app identifiers, developer team, production iCloud container and matching provisioning profiles locally. Keep signing material out of the repository. Use your own Apple developer account and identifiers for a fork.

Hiding apps on iPhone requires the [Family Controls distribution entitlement](https://developer.apple.com/documentation/familycontrols/requesting-the-family-controls-entitlement). The `1.18.0 (61)` TestFlight build includes AutoFill and the expiry widget but omits app hiding. The implementation remains in the source tree. Android work profiles are unaffected.

[Archiving and verification (Chinese)](docs/开发文档.md#商店归档与验证) · [Apple's guide to uploading builds](https://developer.apple.com/help/app-store-connect/manage-builds/upload-builds/)

## Quick start

To try Mixiang on a Mac, install Flutter and Xcode, clone or extract the project, and run these commands from its root.

```sh
flutter pub get
flutter run -d macos
```

Local development works without a server. [Configure Apple signing](docs/开发文档.md#apple-签名和构建) to use iCloud, iOS extensions or Family Controls. See also the build instructions for [Android](#android) and [Windows](#windows-x64). The linked developer and deployment guides are in Simplified Chinese.

### GitHub Actions builds

Fork the repository. In your fork, open **Actions → 云编译 → Run workflow**, select `main` and run it. Enable workflows first if prompted. Pushes to `main` also trigger builds, except for changes limited to Markdown or the `docs/` directory.

Sign in to GitHub and open the run summary to download the **Artifacts**. Each platform builds independently. The workflow also runs static analysis, Flutter tests, sync tests with both Worker storage modes and an Android emulator launch check. Artifacts are kept for 14 days.

| Artifact | How to use it |
| --- | --- |
| `Mixiang-Android.apk` | Test APK. The temporary signing key can change between builds. Export and verify an encrypted backup before uninstalling an older build. |
| `Mixiang-Windows-x64.zip` | Extract the entire directory. Run `Mixiang.exe` with the DLLs and `data` folder in place. |
| `Mixiang-macOS.zip` | Extract `秘箱.app` for local testing. It has an ad hoc signature and has not been notarized by Apple. |
| `Mixiang-iOS-unsigned.ipa` | Contains the app, AutoFill extension and widget. Sign all three targets with the appropriate entitlements before installing on a device. |

The [build workflow](.github/workflows/build.yml) does not need personal secrets or signing certificates. To test Apple services such as iCloud, build with your own team and app identifiers as described in the [signing guide](docs/开发文档.md#apple-签名和构建).

For a release, update and commit `pubspec.yaml`, then push a matching new tag. For instance, `1.18.0+61` maps to `v1.18.0`. Once all four platforms and the tests pass, the workflow verifies the tag, version and file digests, then publishes the four packages and `SHA256SUMS.txt`. It stops if a release or draft already exists for that tag. Branch pushes and manual runs only produce test artifacts.

### Creating a vault and saving your recovery key

Enter and confirm your master password, then choose how to create your recovery key.

- **Generate a key** is the recommended default. Mixiang generates 32 random bytes locally and displays the key as 43 characters.
- **Enter your own key** if you have already generated one with a secure random source. Enter the same 43-character Base64URL key twice. Uppercase and lowercase letters, digits, `-` and `_` are allowed, with an optional trailing `=`. Mixiang validates the encoding and shows the unpadded form. Avoid ordinary passphrases, your master password and keys from other vaults.

Keep the final key somewhere safe. If you forget your master password, select **Use recovery key** (使用恢复密钥) on the unlock screen to reset it. The key only unlocks its original vault. On a new device, open that vault or restore a backup. Creating another vault with the same key gives you an empty vault.

### Cloudflare sync

1. Follow the [self-hosting guide](server/cloudflare-sync/README.md) to deploy one Worker and issue a separate token to each device. The default backend stores encrypted data in Durable Objects SQLite. R2 is optional. Each deployment serves a single vault.
2. On the device with your data, make an independent encrypted backup. If iCloud sync is on, wait for uploads to finish and turn it off. Go to **Settings → Cross-platform sync → Connect Cloudflare Worker** (设置 → 跨平台同步 → 连接 Cloudflare Worker). Enter the HTTPS endpoint and this device's token, test the connection and confirm. Wait for the first sync to finish before adding devices.
3. On a new device, choose **Open an existing Cloudflare vault** (打开已有的 Cloudflare 保险箱) on the welcome screen. Enter the same URL and the new device's token, then unlock with the original master password. If a local vault exists, connect from Settings and review the prompt before switching. **Open the same vault on every device.**
4. While unlocked in the foreground, Mixiang checks for changes periodically and syncs after edits. You can also choose **Sync now** (立即同步). If you changed the master password elsewhere, choose **Use the latest Cloudflare master password** (使用 Cloudflare 最新主密码) on the lock screen and enter the connection details again.

Encryption, decryption and conflict resolution happen locally. Keep a separate backup because deletions propagate. Disconnecting clears the local connection settings and leaves the remote vault intact. Revoke a lost device's token on the server too. See the [sync design](docs/Cloudflare四端同步设计.md) for capacity limits, metadata visible to the server and recovery considerations.

### Migrating from an earlier build

Local builds default to example Apple identifiers and the corresponding iCloud container. Windows uses a separate data directory. Official TestFlight builds keep the original app identifiers and production iCloud container. Before migrating, make a restorable encrypted backup in the previous app. Keep the original installation and your master password or recovery key.

Windows and Android can open an existing `.vbackup` from the welcome screen. On Apple devices, restore from the same Qiniu bucket or sign a build with access to the original iCloud container. Different signing teams do not automatically share containers.

Verify your accounts, one-time codes, notes and recordings before enabling sync. Biometrics, passwordless unlock, local history and app-hiding selections are device-specific. Avoid editing the same vault with different versions at the same time.

## Everyday use

1. **Set up your vault.** Choose a long, unique master password and keep the recovery key in a separate, safe place. To change the password, open Settings → Change master password (设置 → 修改主密码) and verify the current one. New master and account passwords accept English letters, numbers, ASCII punctuation and ordinary spaces. If you type or paste a string containing Chinese characters, full-width characters or emoji, the app rejects the entire input. If your old master password contains these characters, use the recovery key to set a new one. With Auto-lock enabled, the vault locks after five minutes of inactivity. On supported devices with a properly signed build, you can also enable biometric unlock in Settings.
2. **Add accounts and assets.** My platforms (我的平台) sorts entries A–Z, ignoring case in English and using pinyin for Chinese. Choose Add platform, open it, then choose Add account. All four clients accept a TOTP secret or an `otpauth` link. iPhone, Mac and Android can also read QR codes from images, and both phones can scan them with the camera. When signing in, copy the current code from the account details. Under Account assets, add software licenses, domains or memberships, each with a name, notes and an expiration date. Search for part of a name, note, IP address or URL and select a match to open it. Copy an entire note with the button beside it, or select just the text you need.
3. **Track expiration dates.** You can set a separate expiration date or time for each account and asset. All four clients show the expiration list without notification permission. iPhone, Mac and Android can also send system notifications. A date-only entry stays valid through the end of that day, with a reminder at 9 a.m. local time the next day. If you specify a time, the reminder fires at that time. Lock screen notifications hide platform and account names. Apple devices schedule the next 60 reminders and add more as you open or return to the app.
4. **Sync with iCloud.** Sign in to the same Apple Account on each device. On the device with the data you want, enable iCloud sync in Settings. Wait for iCloud Drive to confirm the upload. On another device, choose Open existing iCloud vault (打开已有的 iCloud 保险箱) on the welcome or unlock screen and enter the first device’s master password. The download screen shows how many files are ready. If the devices already have separate vaults, Mixiang prompts you to verify the cloud vault’s master password before switching and keeps an encrypted copy of the original local vault.
5. **Back up and restore on Apple devices.** In Settings, choose Create encrypted backup to save a snapshot to Mixiang’s iCloud backup folder. Choose Browse and restore backups (浏览并恢复备份) to select a snapshot by date. You can recover one account with its assets, restore a single note, or confirm a full rollback to the snapshot. On a new device, choose a previous backup from the welcome screen and open it with the corresponding master password or recovery key.

For Qiniu Cloud backups on iPhone, Mac or Android, unlock Mixiang and open Settings → Plugins → Qiniu Cloud backup (设置 → 插件 → 七牛云备份). Enter the name of your East China bucket, your AccessKey and your SecretKey. An HTTPS download domain is optional. On Apple devices, settings you save manually can sync in encrypted form with the same vault through iCloud. On a new device, choose Restore from Qiniu Cloud backup on the welcome screen and enter the connection details. Qiniu normally keeps the latest snapshot. Mixiang reads back and verifies each new snapshot before removing verified older versions. It retains backups if it detects concurrent changes or cannot establish their origin.

The sync folder retains earlier encrypted versions. Deletions sync across devices. After a master password change, each device uses the new password once it receives the update. Earlier backups still open with the master password in effect when you created them.

Mixiang encrypts local records, iCloud records and snapshots with AES-256-GCM. It uses PBKDF2-HMAC-SHA256 with a random salt to derive a key from your master password. That key protects the randomly generated vault key. The recovery key can independently unlock the same vault. If you lose all credentials and authorized devices, the developer cannot decrypt your data for you.

Auto-lock is on by default and applies to each device separately. It locks the vault when you switch apps, minimize the Mac window or send the mobile app to the background. With Auto-lock off, you can resume work immediately or use the manual lock button. If biometric unlock is enabled, the app prompts for it when you return. After unlocking, you return to the last screen used on this device. Unfinished account and asset edits return as drafts. Select Save to commit them.

Settings → Vault security (设置 → 保险箱安全) has two more device-specific options. Neither transfers through iCloud sync or encrypted backups.

- **Passwordless unlock** is off by default. Verify your current master password once to enable it. This turns off biometrics and Auto-lock and opens the vault directly on this device. **Anyone with access to the unlocked device can open the vault and copy passwords.** After a manual lock, you must unlock once with the master password, even if you quit and reopen the app. Disabling passwordless unlock restores your previous Auto-lock setting. You can turn biometrics back on manually. Separate note passwords remain in effect.
- **Mask account passwords with asterisks** is on by default. In account details or when adding or editing an account, select the eye icon to reveal the password temporarily and select it again to hide it. Switching accounts, locking the vault or putting the app in the background hides it again. Account details omit the eye icon if the account has no password. Copy always copies the actual password. Turning off masking displays passwords in plain text and hides the eye icon.

## Quick actions

- On iPhone, Mac and Android, you can expand platforms in place and drag the floating index button in My platforms. Select `ABC` or `123` to see only the initials or leading digits present in the current results. The panel closes after selection. If all entries start with letters, the number button disappears, and vice versa. Use search for names starting with symbols.
- Search Chinese names by characters, full pinyin or initials. For example, `百度`, `baidu` and `bd` all find 百度. Platform filtering covers accounts, linked logins and asset notes. It excludes passwords and TOTP secrets. On Mac, press ⌘F to focus the platform filter or ⌘K on the unlocked home screen to open Quick Find. Press Return to open the first result.
- Where inline expansion is available, select a platform card to see its accounts and another card to switch. Select a one-time code or Copy password to copy without leaving the list. Open an account to see its assets. You can copy server addresses, ports, URLs and credentials separately from account and asset notes. Mixiang identifies these locally and never runs commands from notes.
- In the login tree, select a node to open a linked account. You can link assets to notes. Existing note and folder access rules still apply. Calculate renewals from today or the current expiration date. If the target month is shorter, the date falls on its last day. Recording a renewal only changes the date and never charges you.
- The AI assistant can record renewals or change advance reminders for up to 30 assets with existing expiration dates at once. Check each account and asset before confirming. Canceling a batch leaves all assets unchanged. Mixiang also cancels the batch if an asset appears twice or changes during review.
- When you return, Mixiang restores expanded items, asset details, settings pages and scroll positions. It saves ordinary filters in encrypted navigation data on this device and excludes suspected hidden-menu passcodes. You must repeat authorization, password entry and confirmation of destructive actions.

### Recovery and device management

1. In Settings → Security and recovery (设置 → 安全与恢复), open Security check, Trash or Password history. The local check flags reused or short passwords, missing TOTP setup, broken login links and conflict copies awaiting review. Trash keeps deleted platforms, accounts and assets for 30 days. Notes have their own trash. Password history is on by default and keeps up to five previous passwords per account. Turning it off clears them. Account trash and password history are encrypted and stored only on this device. Recovery requires your current master password.
2. Browse and restore backups lets you restore an asset, account, note or the entire vault. Review the differences first, then choose Restore as a copy when available. Restoring one asset leaves the account’s current password and TOTP settings intact. Pre-restore snapshot (恢复前快照) shows the local encrypted snapshot taken immediately before the latest restore. Each new restore replaces this recovery point.
3. Before uploading to Qiniu, Mixiang checks that your local vault includes remote changes. If it cannot verify a version, keep the original snapshot and sync first or review the differences manually. Replacing a snapshot requires a second confirmation if it would remove two or more items. Concurrent uploads from several devices can temporarily leave multiple snapshots.
4. Settings → Device management (设置 → 设备管理) is optional, off by default and applies only to iCloud sync on current clients. Update all devices, then enable it on the first device and verify the master password. On a new device, use the same iCloud account to open and unlock the same vault. Generate a five-minute authorization code in Device management. Scan it with a trusted iPhone or enter it on a trusted Mac. Check the device name and verify the master password. Refresh on the new device to sync.
5. The trusted device list is encrypted separately in the app’s iCloud container. Removing a device takes effect when that device receives the policy update. This cannot remotely erase local data or backups. Older clients do not check the list. If you lose all authorized devices, you can reset the trusted list with your current master password. This invalidates all previous authorization codes.

## Linked logins

Suppose you use your Google account to sign in to another site. Save the Google account first. Add or edit the other site’s account, choose Link login account (关联登录账户), find the Google account, select it and save. Leave the password blank if the site has no separate password. In the site’s account details, choose Sign in with Google to view the Google password and verification code. The Google account also lists all accounts that depend on it. Change or remove those links before deleting the Google account.

Mixiang stores only a reference to the linked account. Assets and expiration reminders stay with the original site. Mixiang never copies the Google password into that site’s record or autofills it on that site’s domain. Display preferences for passwords do not affect storage or backup encryption.

## Advance reminders

All four clients show the expiration list. To receive notifications on iPhone, Mac or Android, allow Mixiang to send notifications. Edit an asset under its account, set an expiration date and select 1 day before or 7 days before. The advance reminder arrives at 9 a.m. local time on the selected day for date-only entries, or at the specified time of day for entries with a time. The original expiration reminder remains scheduled. Existing assets have advance reminders off by default. The setting syncs with the asset.

## AI assistant

Unlock Mixiang and open Settings → Plugins → AI assistant (设置 → 插件 → AI 助手). Ask “Which assets expire next month?” and follow up with “Remind me seven days before the second one expires.” Verify the account and asset, choose Confirm to save, then select a record in the reply to view its details. Return to the assistant to continue the conversation. Long-press a message on iPhone or right-click it on Mac to copy the whole message or select part of the text.

The assistant can create platforms, add or edit accounts and assets, and create or append to notes. When you ask it to generate an account password, Mixiang creates and stores the password on your device. You still need to change the password on the website itself.

Open Model settings in the upper-right corner to change the provider, HTTPS endpoint, model or API key. The default is DeepSeek’s `deepseek-flash`. Settings sync in encrypted form with the same vault. When you send a message, the selected provider receives your question and the summaries needed to answer it, including relevant names and dates. Account passwords and 2FA secrets stay on your device. Closing the assistant, putting the app in the background or locking the vault ends the conversation.

## Hiding apps on Android

1. Unlock Mixiang, enter `/privacy` in the search box under My platforms (我的平台), and set a local access password. On subsequent visits, type that password in the same search box, then open Settings → Plugins → Hide Apps (设置 → 插件 → 应用隐藏).
2. Check the management permissions for the current profile. If Android allows it, tap Learn how to create a work profile (了解如何创建工作资料) and read the prompts before deciding whether to proceed. Once the profile is ready, open the copy of Mixiang with the briefcase badge. Create or sync a vault, set an access password for this profile, and install the apps you want to manage in the work profile.
3. In a profile with the required permissions, enable the plugin and tap Select apps (选择应用). Check the app names and package names, then save. Tap Hide selected apps (隐藏所选应用) to temporarily disable access while keeping their data. Tap Show again (恢复显示) to use them again. Disabling the plugin attempts to restore visibility and clear your selection.

**Permissions** — A regular installation or standard device administrator privileges alone are insufficient. Mixiang can only manage apps in a work profile it controls, on a device it is authorized to manage, or within a scope explicitly delegated by an administrator. Hiding an app in the work profile leaves the personal copy unaffected. Mixiang excludes itself, system apps, the launcher, enabled keyboards, and other essential apps. [Android permission reference](https://developer.android.com/reference/android/app/admin/DevicePolicyManager#setApplicationHidden(android.content.ComponentName,%20java.lang.String,%20boolean))

**Before migrating** — Unhide the apps and back up your work profile data. The access password, app selection, and visibility settings stay in the current profile. Removing the work profile deletes its apps and local data. If your permissions are revoked, keep Mixiang’s local data intact and ask your administrator to restore access.

## Android features

| Feature | Setup and limitations |
| --- | --- |
| Biometrics | Enable in Settings → Vault security (设置 → 保险箱安全). The device must support strong biometrics and have a biometric enrolled. If enrollment changes, you may need your master password to enable the feature again. |
| Autofill | On Android 8 or later, choose Mixiang under Settings → System Autofill (设置 → 系统自动填充). Save a URL, username, and password for the account. After unlocking, check the requesting app’s package name and login domain, then select an account and confirm. Mixiang cannot verify the app’s signature or ownership of the website. Cancel any request you don’t recognize. |
| One-time codes | When adding or editing an account, enter the key manually, paste a link, scan a QR code, or read one from a local image. |
| Voice notes | Allow microphone access to record and play audio. Transcription requires Android 13 or later, an on-device speech service that accepts recorded audio, and an offline Chinese speech pack. On unsupported devices, Mixiang keeps the recording without automatically uploading it for cloud transcription. [Android audio input](https://developer.android.com/reference/android/speech/RecognizerIntent#EXTRA_AUDIO_SOURCE) |
| Expiry notifications | Allow notifications for expiry dates and advance reminders. Notifications show only the number of items. System power-saving settings may delay delivery. |
| Home screen widget | Add the 秘箱 · 到期清单 widget and unlock Mixiang once to refresh it. Item titles and expiry dates remain visible while the vault is locked. Tap the widget and unlock Mixiang to view details. |
| Backup and sync | Import or export encrypted backups with the system file picker, or use Qiniu Cloud Backup. Each backup is limited to 32 MiB. Cross-platform sync uses a self-hosted Cloudflare Worker. Android does not connect to iCloud. |

## Hiding apps on iPhone

Unlock Mixiang on iOS 16 or later with Family Controls enabled. The first time, enter `/privacy` in the My platforms (我的平台) search box, type a local access password twice, and save. From then on, enter your password in the same search box. The `/privacy` command cannot reset it. Once verified, the search box clears and you can open Settings → Plugins → Hide Apps (设置 → 插件 → 应用隐藏). To change the password on this iPhone, tap Change access password (修改开启密码), enter the current password and the new one twice, then save. Passwords are case-sensitive and accept ASCII letters, digits, symbols, and spaces.

Hide menu in background (进入后台后自动隐藏菜单) is on by default. If you turn it off, the menu remains visible when you unlock the same vault again on this iPhone. Turn it back on to hide the menu the next time you leave the app or lock Mixiang. This setting affects only the menu. Auto-lock and the visibility of hidden apps are independent.

The plugin is off by default. When you first enable it, allow Mixiang to access Screen Time on this device. Tap Select apps (选择应用), expand each category, and select individual apps. Save and tap Hide selected apps (隐藏所选应用). iOS hides these apps and prevents them from launching. You can select up to 50 apps on each iPhone. Each device has its own settings.

Tap Show again (恢复显示) to restore access and keep your selection for next time. Turning off the plugin unhides the apps and clears the selection. If you cannot open Mixiang, revoke its access in iPhone Settings → Screen Time. [Alock](https://github.com/luoxuhai/Alock) inspired this feature. Mixiang implements it independently using Apple’s system APIs.

## iPhone AutoFill

Open and unlock Mixiang. Go to Settings → System AutoFill (设置 → 系统自动填充) to open the iPhone AutoFill settings. Enable 秘箱, return to Mixiang, and unlock it again to refresh keyboard suggestions.

Save the sign-in URL, username, and password for the account. If you sign in at `login.example.com`, save that exact domain. When Safari or an app that supports AutoFill supplies the same domain, choose an account from the password suggestions. If you enabled biometrics in Mixiang, you can use Face ID or Touch ID. You can also enter your master password.

## iPhone expiry widget

After a fresh installation, or if this device has no expiry summary yet, open and unlock Mixiang once. Existing summaries migrate automatically. Touch and hold an empty area on the Home Screen, tap Edit → Add Widget, search for 秘箱, and choose the small or medium 到期提醒 widget. Tap it to open the expiry list. Each entry shows the item name, platform, and date. Passwords, verification codes, and notes stay in the vault.

While Mixiang is locked, the widget continues to update the days remaining from the last summary. After restarting your iPhone, unlock the phone once. Only the widget summary uses [file protection that permits access after the first unlock](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication). The file is excluded from system backups. The widget displays distinct messages when no summary has been generated, the summary is temporarily unreadable, or nothing is due. Opening item details still requires unlocking Mixiang.

## Notes

Open Notes (备忘录) from the sidebar on Mac or the bottom of the screen on your phone. Create a note, add a title and body, and optionally include a checklist. Mixiang automatically encrypts and saves edits. Search titles, text, or checklist items, pin frequently used notes, and organize them into folders. You can restore deleted notes from Recently Deleted (最近删除). Permanent deletion requires confirmation.

Swipe left on a note to move it to Recently Deleted. Use the actions menu on a note or folder to set a separate password. If both are locked, unlock the folder first, then the note. Protected content locks again when the app enters the background, even if vault auto-lock is off.

In Settings → Notes (设置 → 备忘录), you can change Search locked notes (搜索加锁的备忘录) or remove all note and folder passwords. Both actions require your current master password. Search is off for locked notes by default, and the preference is saved separately for each vault on each device. Matching locked items still require authentication to open. The AI assistant cannot search or edit protected notes. Separate passwords control access within the app. The note body still uses the vault key, and older app versions cannot enforce these locks.

Mixiang saves recordings in encrypted chunks with each note and transfers them between devices when Worker or iCloud sync is enabled. iPhone, Mac, and Android can use on-device speech recognition where supported. Windows can store synced recordings but does not yet support recording, playback, or transcription.

Notes are stored in the vault and use the same vault key as accounts. With Worker or iCloud sync enabled, you can continue editing on another unlocked device. If two devices edit the same note offline, Mixiang keeps a conflict copy.

## Using multiple devices

For iCloud, create and upload a vault on one iPhone or Mac. Sign in with the same Apple Account on your other Apple devices. On the welcome screen, open the existing vault and enter the master password you used on the first device. Each device can edit offline and resume syncing when unlocked and online. On Windows and Android, follow the [four-platform sync guide](#cloudflare-sync) to connect to a Worker.

With iCloud sync enabled, Mixiang checks for new versions every four seconds while unlocked in the foreground. It downloads and merges any updates. After one device finishes uploading, the others still need to wait for iCloud to deliver the changes.

Mixiang merges changes to different accounts independently. If your iPhone adds account A and your Mac deletes account B, both devices will keep A and remove B once they receive all updates.

When several devices edit different assets in the same account offline, Mixiang compares the changes with their common version and merges edits it can verify are independent. If edits to the same asset conflict or a merge would be unsafe, Mixiang preserves both versions. Look under the relevant platform for an account marked Conflict copy (冲突副本), compare the versions, then edit or delete the extra copy in the account details.

If one device deletes an account while another edits it offline, the original is deleted and the offline edits survive in a copy. Concurrent changes to a platform’s name resolve to a single name, and its accounts stay attached. Mixiang compares record dependencies or server versions, so differences between device clocks do not determine which password survives.

## Building locally

### Android

Use Flutter 3.47.4, JDK 17 and the Android SDK. Run these commands from the project root. Keep dependency resolution enabled for the release build so Flutter regenerates the native plugin registry.

```sh
flutter pub get --enforce-lockfile
flutter build apk --release
```

The APK is at `build/app/outputs/flutter-apk/app-release.apk`. Without `android/key.properties`, it uses a development signature. For continued distribution, keep a stable [signing key](https://developer.android.com/studio/publish/app-signing) and set `storeFile`, `storePassword`, `keyAlias` and `keyPassword` in that file. Never commit the key or the signing configuration. A temporary CI signature may prevent installing over an older build. Verify that you can restore a backup before uninstalling.

Mixiang keeps the encrypted vault in private app storage and uses Android Keystore for passwordless unlock. Use the system file picker to import or export `.vbackup` files up to 32 MiB each. See [Android features](#android-features) for permissions, recordings, Autofill and widgets.

### Windows x64

Extract the entire release archive and launch `Mixiang.exe`. The vault lives under `%LOCALAPPDATA%\MixiangOpenSource` for the current Windows user. Create a vault or open a `.vbackup` file with its original master password or recovery key. Export encrypted backups in Settings. Windows reads and writes backup files up to 32 MiB each, so check the size before moving a vault with many recordings. Windows supports Cloudflare Worker sync. iCloud and Qiniu backups are unavailable on Windows.

To build on Windows, install Flutter 3.47.4, Visual Studio 2022 with Desktop development with C++, CMake and the Windows SDK. The output is in `build\windows\x64\runner\Release`.

```powershell
flutter pub get
flutter build windows --release
flutter test -d windows integration_test/windows_vault_app_test.dart
```

### iPhone and Mac

The project has been tested with Flutter 3.47.4 and Xcode 26.1.1. The minimum deployment targets are iOS 15 and macOS 12.

```sh
flutter pub get
flutter run -d macos
flutter build macos --release
```

For a local iPhone build check, compile without signing. Configure signing for your team in Xcode before installing on a device.

```sh
flutter build ios --release --no-codesign
```

## Testing

```sh
dart analyze lib test integration_test
flutter test --no-pub --concurrency=4
flutter test -d macos integration_test/vault_app_test.dart
```

Automated tests use temporary vaults, synthetic data and simulated transfers. Verify real cloud delivery and system extensions on the target devices. The optional [iPhone device registration tool](server/device-registration/README.md) runs separately.

## License

Mixiang is available under the [PolyForm Noncommercial License 1.0.0](LICENSE). **Commercial use of this version requires separate permission.** The license covers the clients, services, scripts and documentation licensed by Jonasen in this repository. Third-party dependencies retain their own licenses.

- **Permitted uses** include studying, forking, modifying, using and distributing Mixiang for noncommercial purposes such as personal password management, experiments and noncommercial self-hosting.
- **Commercial uses** include integrating Mixiang into a paid product, offering a paid hosting service or using it in commercial business operations. See the [full terms](https://polyformproject.org/licenses/noncommercial/1.0.0) for specific provisions covering educational institutions and other organizations.
- **When redistributing**, give recipients the license text or the URL above and keep the required attribution in [NOTICE](NOTICE). You can include both `LICENSE` and `NOTICE` with source or binaries.

The commercial restriction makes this a source-available project. It falls outside the [Open Source Definition](https://opensource.org/osd).

**Earlier versions** — [Commit `268cad3`](https://github.com/jonasen1988/mixiang-open-source/blob/268cad3fdf22c67b2cf6370539b05b73477700d2/LICENSE) and earlier versions distributed under MIT retain their original license. GitHub release `v1.16.0` and the uploaded `1.18.0 (61)` TestFlight builds predate the change. Where version numbers overlap, check the license shipped with the exact commit or package.
