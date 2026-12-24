#!/usr/bin/env python3
"""Prepare and verify TestFlight packages locally. No uploads or provisioning changes.

Run check, archive, export, then verify for each platform with the same flags.
Examples:
    python3 scripts/testflight/archive.py ios check --without-family-controls
    python3 scripts/testflight/archive.py macos check
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
from hashlib import sha1, sha256
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FAMILY = "com.apple.developer.family-controls"
AUTOFILL = "com.apple.developer.authentication-services.autofill-credential-provider"
GROUPS = "com.apple.security.application-groups"
CLOUD = "com.apple.developer.icloud-container-environment"
CONTAINERS = "com.apple.developer.icloud-container-identifiers"
DRIVE = "com.apple.developer.ubiquity-container-identifiers"
TEAM = "com.apple.developer.team-identifier"
PROFILES = {
    "ios": {
        "Runner": "Mixiang App Store iOS",
        "ExpiryWidget": "Mixiang App Store Widget",
        "CredentialProvider": "Mixiang App Store AutoFill",
    },
    "macos": {"Runner": "Mixiang App Store macOS"},
}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def output(*args):
    return subprocess.check_output(args, cwd=ROOT, stderr=subprocess.PIPE)


def run(*args):
    print("→", *args, flush=True)
    subprocess.run(args, cwd=ROOT, check=True)


def verify_installer_permissions(bom):
    # Check the installer manifest. The permissions after extraction can
    # depend on the account and umask used to run pkgutil.
    for row in output("lsbom", "-p", "mf", bom).decode().splitlines():
        raw, path = row.split("\t", 1)
        mode = int(raw, 8)
        if stat.S_ISDIR(mode):
            required = stat.S_IROTH | stat.S_IXOTH
        elif stat.S_ISREG(mode):
            required = stat.S_IROTH
        else:
            continue
        require(mode & required == required,
                f"Mac 安装包内的 {path} 不允许普通用户访问。请在独立目录使用 umask 022 重新归档和导出。")


def signing_config():
    path = ROOT / "native/apple/Signing.open-source.local.xcconfig"
    require(path.is_file(), f"请复制 Signing.example.xcconfig 到 {path} 并设置团队和应用标识。")
    config = path.read_text()
    team = re.search(r"(?m)^\s*DEVELOPMENT_TEAM\s*=\s*([A-Z0-9]{10})\s*$", config)
    bundle = re.search(r"(?m)^\s*VAULT_BUNDLE_ID\s*=\s*([A-Za-z0-9.-]+)\s*$", config)
    require(team and bundle, "请在本机签名配置中填写 DEVELOPMENT_TEAM 和 VAULT_BUNDLE_ID。")
    require(not bundle[1].startswith(("org.example.", "com.example.")), "请将示例标识替换为已注册的 App ID。")
    return team[1], bundle[1]


def flutter_path():
    if os.environ.get("FLUTTER_ROOT"):
        return Path(os.environ["FLUTTER_ROOT"]) / "bin/flutter"
    if shutil.which("flutter"):
        return Path(shutil.which("flutter"))
    raise ValueError("找不到 Flutter，请设置 FLUTTER_ROOT 或 PATH。")


def signing_identities(team):
    listing = output("security", "find-identity", "-v").decode()
    return {
        digest.upper(): name.split(":")[0]
        for digest, name in re.findall(r'([0-9a-fA-F]{40}) "([^"]+)"', listing)
        if name.endswith(f"({team})")
    }


def read_profile(path):
    return plistlib.loads(output("security", "cms", "-D", "-i", path))


def local_profiles(names):
    result = {}
    for relative in ("Developer/Xcode/UserData/Provisioning Profiles", "MobileDevice/Provisioning Profiles"):
        folder = Path.home() / "Library" / relative
        for path in folder.glob("*"):
            if path.suffix not in (".mobileprovision", ".provisionprofile"):
                continue
            try:
                profile = read_profile(path)
            except (subprocess.CalledProcessError, plistlib.InvalidFileException):
                continue
            name = profile.get("Name")
            if name in names and (name not in result or
                                  result[name]["CreationDate"] < profile["CreationDate"]):
                result[name] = profile
    return result


def only(paths, label):
    paths = list(paths)
    require(len(paths) == 1, f"需要唯一的 {label}，实际找到 {len(paths)} 个。")
    return paths[0]


class Release:
    def __init__(self, platform, build, destination, without_family_controls=False):
        require(not without_family_controls or platform == "ios", "--without-family-controls 仅适用于 ios。")
        self.without_family_controls = without_family_controls
        self.platform = platform
        self.mac = platform == "macos"
        self.team, self.bundle = signing_config()
        match = re.search(r"(?m)^version:\s*([\d.]+)\+(\d+)", (ROOT / "pubspec.yaml").read_text())
        require(match, "pubspec.yaml 缺少版本号和构建号。")
        self.version = match[1]
        self.build = build or match[2]
        require(re.fullmatch(r"[1-9]\d*", self.build), "构建号必须为正整数。")
        suffix = "-without-family-controls" if without_family_controls else ""
        self.folder = (destination or ROOT / "build/testflight" / platform /
                       f"{self.version}-{self.build}{suffix}").resolve()
        self.archive = self.folder / "Mixiang.xcarchive"
        self.export = self.folder / "export"
        self.profiles = PROFILES[platform]

    def identifier(self, target):
        return self.bundle if target == "Runner" else f"{self.bundle}.{target}"

    def check(self, need_installer):
        require(all((ROOT / name).is_file() for name in ("LICENSE", "NOTICE", "lib/plugins/ai_assistant.dart")),
                "请在包含 LICENSE 和 NOTICE 的秘箱源码目录中运行。")
        ids = signing_identities(self.team)
        certificates = {digest for digest, name in ids.items() if name == "Apple Distribution"}
        require(certificates, "本机缺少本团队有效的 Apple Distribution 证书及私钥。")
        available = local_profiles(self.profiles.values())
        self.selected = {}
        for target, name in self.profiles.items():
            p = available.get(name)
            require(p, f"缺少描述文件 {name}，请安装到 Xcode。")
            self.check_profile(target, p)
            # Apple identifies a signing identity by the SHA-1 fingerprint of its public certificate.
            certificates &= {sha1(c).hexdigest().upper() for c in p["DeveloperCertificates"]}
            require(certificates, f"{name} 与当前 Apple Distribution 证书不匹配。")
            self.selected[target] = p["UUID"]
            print(f"✓ {target} · {name}")
        self.signer = sorted(certificates)[0]
        if self.mac and need_installer:
            installers = [digest for digest, name in ids.items()
                          if name in {"3rd Party Mac Developer Installer", "Mac Installer Distribution"}]
            require(installers, "Mac 导出 .pkg 需要本团队的 Mac Installer Distribution 证书及私钥。"
                    "Apple Distribution 或 Developer ID Installer 不能替代。可以先运行 macos archive。")
            self.installer = installers[0]

    def check_profile(self, target, p):
        name = self.profiles[target]
        require(p["Name"] == name, f"签名配置不一致，期望 {name}。")
        require(p["ExpirationDate"] > datetime.now(timezone.utc).replace(tzinfo=None),
                f"描述文件 {name} 已过期。")
        expected = "OSX" if self.mac else "iOS"
        require(expected in p["Platform"] and self.team in p["TeamIdentifier"] and
                not p.get("ProvisionedDevices") and not p.get("ProvisionsAllDevices"),
                f"{name} 的平台、开发团队或分发方式不适用于 App Store。")
        if not self.mac:
            require(p["Entitlements"].get("beta-reports-active"), f"{name} 缺少 TestFlight 分发权限。")
        self.check_rights(target, p["Entitlements"], profile=True)

    def check_rights(self, target, rights, profile=False):
        label = self.profiles[target] if profile else self.identifier(target)
        identity = "com.apple.application-identifier" if self.mac else "application-identifier"
        require(rights.get(identity) == f"{self.team}.{self.identifier(target)}" and
                rights.get(TEAM) == self.team, f"{label} 的应用标识或团队不匹配。")
        require(not rights.get("get-task-allow") and not rights.get("com.apple.security.get-task-allow"),
                f"{label} 仍允许调试。")
        if not self.mac:
            if self.without_family_controls:
                if not profile:
                    require(FAMILY not in rights, f"{label} 仍含应排除的 Family Controls 权限。")
            elif target == "Runner":
                require(rights.get(FAMILY) is True,
                        f"{label} 缺少 Family Controls 分发权限。请在 Apple 批准分发后重新生成并"
                        "安装包含 com.apple.developer.family-controls 的 App Store 描述文件。")
            if target in ("Runner", "CredentialProvider"):
                require(rights.get(AUTOFILL), f"{label} 缺少自动填充权限。")
            require("group." + self.bundle in rights.get(GROUPS, []), f"{label} 缺少共享应用组。")
        elif not profile:
            require(rights.get("com.apple.security.app-sandbox"), "Mac App Store 应用未启用沙盒。")
        if target == "Runner":
            environment = rights.get(CLOUD, [])
            require(environment == "Production" or
                    (profile and isinstance(environment, list) and "Production" in environment),
                    f"{label} 未启用 iCloud Production。")
            for key in (CONTAINERS, DRIVE):
                require("iCloud." + self.bundle in rights.get(key, []), f"{label} 缺少 iCloud 容器 {key}。")

    def signing_settings(self):
        source = ROOT / ("macos/Runner/CloudRelease.entitlements" if self.mac
                         else "ios/Runner/Runner.entitlements")
        rights = plistlib.loads(source.read_bytes())
        if self.without_family_controls:
            require(rights.pop(FAMILY, None) is True, "无法从主应用权限文件中移除 Family Controls。")
        candidate = self.folder / "Generated/Runner.entitlements"
        candidate.parent.mkdir(parents=True, exist_ok=True)
        candidate.write_bytes(plistlib.dumps(rights, sort_keys=False))
        settings = [f"VAULT_{self.platform.upper()}_ENTITLEMENTS={candidate}"]
        if self.mac:
            settings.append("VAULT_ENTITLEMENTS_PREFIX=Cloud")
        if self.without_family_controls:
            settings.append("SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) MIXIANG_WITHOUT_FAMILY_CONTROLS")
        return settings

    def make_archive(self):
        require(not self.archive.exists(), f"{self.archive} 已存在，请修改构建号或指定其他输出目录。")
        flutter = flutter_path()
        require(flutter.is_file(), "找不到 Flutter，请设置 FLUTTER_ROOT 或 PATH。")
        self.folder.mkdir(parents=True, exist_ok=True)
        defines = ["--dart-define=MIXIANG_WITHOUT_FAMILY_CONTROLS=true"] if self.without_family_controls else []
        run(flutter, "build", self.platform, "--config-only", "--release",
            f"--build-name={self.version}", f"--build-number={self.build}", *defines)
        settings = [
            "CODE_SIGN_STYLE=Manual", f"DEVELOPMENT_TEAM={self.team}",
            f"CODE_SIGN_IDENTITY={self.signer}", "VAULT_ICLOUD_ENVIRONMENT=Production",
            *self.signing_settings(),
            "PROVISIONING_PROFILE_SPECIFIER=$(MIXIANG_PROFILE_$(TARGET_NAME))",
            *(f"MIXIANG_PROFILE_{name}={uuid}" for name, uuid in self.selected.items()),
        ]
        run("xcodebuild", "-workspace", f"{self.platform}/Runner.xcworkspace",
            "-scheme", "Runner", "-configuration", "Release",
            "-destination", "generic/platform=" + ("macOS" if self.mac else "iOS"),
            "-archivePath", self.archive, *settings, "archive")
        self.verify_archive()

    def verify_app(self, app):
        run("codesign", "--verify", "--deep", "--strict", app)
        resources = app / "Contents/Resources" if self.mac else app
        manifest = ROOT / "native/apple/PrivacyInfo.xcprivacy"
        require(plistlib.loads((resources / manifest.name).read_bytes()) == plistlib.loads(manifest.read_bytes()),
                "主程序缺少当前版本的隐私清单。")
        framework_root = app / "Contents" if self.mac else app
        dart = (framework_root / "Frameworks/App.framework/App").read_bytes()
        require(b"vault/apple" in dart, "Flutter 产物缺少保险箱原生服务。")
        if self.without_family_controls:
            require(b"vault/app-privacy" not in dart, "Flutter 产物仍引用应用隐藏通道。")
        for target in self.profiles:
            package = app if target == "Runner" else app / "PlugIns" / f"{target}.appex"
            contents = package / "Contents" if self.mac else package
            data = plistlib.loads((contents / "Info.plist").read_bytes())
            require(data.get("CFBundleIdentifier") == self.identifier(target) and
                    data.get("CFBundleShortVersionString") == self.version and
                    str(data.get("CFBundleVersion")) == self.build,
                    f"{target} 的应用标识、版本或构建号不匹配。")
            signer = subprocess.run(["codesign", "-dv", "--verbose=4", package],
                                    check=True, capture_output=True, text=True).stderr
            require("Authority=Apple Distribution:" in signer, f"{target} 未使用 Apple Distribution。")
            self.check_rights(target, plistlib.loads(output("codesign", "-d", "--entitlements", ":-", package)))
            if self.without_family_controls and target == "Runner":
                linked = output("xcrun", "otool", "-L", contents / data["CFBundleExecutable"])
                require(b"/FamilyControls.framework/" not in linked and b"/ManagedSettings.framework/" not in linked,
                        "候选构建仍链接应用隐藏框架。")
            profile = contents / ("embedded.provisionprofile" if self.mac else "embedded.mobileprovision")
            self.check_profile(target, read_profile(profile))
            print(f"✓ {target} · {self.version} ({self.build}) · Apple Distribution")

    def verify_archive(self):
        apps = self.archive / "Products/Applications"
        self.verify_app(only(apps.glob("*.app"), f"{apps} 下的应用"))

    def export_archive(self):
        self.verify_archive()
        require(not self.export.exists(), f"{self.export} 已存在，请保留原导出包并指定新目录。")
        options = {
            "method": "app-store-connect", "destination": "export", "signingStyle": "manual",
            "testFlightInternalTestingOnly": False,
            "teamID": self.team, "signingCertificate": self.signer,
            "iCloudContainerEnvironment": "Production", "manageAppVersionAndBuildNumber": False,
            "provisioningProfiles": {self.identifier(k): v for k, v in self.selected.items()},
        }
        if self.mac:
            options["installerSigningCertificate"] = self.installer
        plist = self.folder / "ExportOptions.plist"
        plist.write_bytes(plistlib.dumps(options))
        run("xcodebuild", "-exportArchive", "-archivePath", self.archive,
            "-exportOptionsPlist", plist, "-exportPath", self.export)
        self.verify_export()

    def verify_export(self):
        suffix = ".pkg" if self.mac else ".ipa"
        file = only(self.export.glob("*" + suffix), f"{self.export} 下的 {suffix}")
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp) / "expanded"
            if self.mac:
                signature = output("pkgutil", "--check-signature", file).decode()
                require(any(name in signature for name in
                            ("3rd Party Mac Developer Installer:", "Mac Installer Distribution:"))
                        and f"({self.team})" in signature, "Mac 安装包证书或团队不匹配。")
                run("pkgutil", "--expand-full", file, folder)
                apps = folder.glob("**/Payload/*.app")
            else:
                run("ditto", "-x", "-k", file, folder)
                apps = (folder / "Payload").glob("*.app")
            app = only(apps, "导出包内的应用")
            if self.mac:
                verify_installer_permissions(app.parent.parent / "Bom")
            self.verify_app(app)
        print(f"✓ {file}\nSHA-256  {sha256(file.read_bytes()).hexdigest()}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("platform", choices=PROFILES)
    parser.add_argument("action", choices=("check", "archive", "export", "verify"))
    parser.add_argument("--build-number", help="覆盖 pubspec.yaml 中的构建号")
    parser.add_argument("--without-family-controls", action="store_true",
                        help="仅 iOS 候选构建，排除应用隐藏及 Family Controls 权限")
    parser.add_argument("--output", type=Path, help="包含 Mixiang.xcarchive 与 export/ 的目录")
    args = parser.parse_args()
    release = Release(args.platform, args.build_number, args.output, args.without_family_controls)
    if args.without_family_controls:
        print("iOS 候选构建 · 不包含应用隐藏和 Family Controls 权限")
    print(f"{release.platform} · {release.version} ({release.build}) · {release.folder}", flush=True)
    if args.action == "verify":
        release.verify_archive()
        release.verify_export()
        return
    release.check(need_installer=args.action != "archive")
    if args.action == "archive":
        release.make_archive()
    elif args.action == "export":
        release.export_archive()


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr.decode() if isinstance(error.stderr, bytes) else error.stderr, file=sys.stderr)
        sys.exit(f"命令失败，退出码 {error.returncode}。{error.cmd[0]}")
    except (ValueError, KeyError, OSError, plistlib.InvalidFileException) as error:
        sys.exit(f"无法继续。{error}")
