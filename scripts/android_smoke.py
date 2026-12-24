"""Check an installed release APK on a fresh, unlocked Android test emulator.

Run python3 scripts/android_smoke.py [--serial emulator-5554] with adb on PATH.
The default check never installs or clears an app, types credentials, or contacts
a Worker. MIXIANG_ANDROID_PRIVACY_SMOKE=1 additionally tests the Android profile
owner policy on the single-use, GitHub-hosted emulator created by android_emulator.sh.
It uses synthetic local passwords and a disposable, code-free test package.
"""

import argparse
import os
import re
import secrets
import subprocess
import sys
import time
import xml.etree.ElementTree as ET


PACKAGE = 'org.example.mixiang'
FIXTURE = PACKAGE + '.fixture'
EMULATOR = re.compile(r'emulator-[0-9]+')


def adb(*args, timeout=15):
    # Do not print the subprocess output, even on timeout or malformed XML.
    try:
        result = subprocess.run(
            ['adb', *args], stdin=subprocess.DEVNULL, capture_output=True, timeout=timeout
        )
    except OSError:
        raise RuntimeError('Cannot run adb. Check Android platform-tools on PATH.') from None
    except subprocess.TimeoutExpired:
        raise RuntimeError('adb command timed out.') from None
    if result.returncode:
        raise RuntimeError('adb command failed. Check emulator and APK setup.')
    return result.stdout.decode('utf-8', errors='replace')


def select_emulator(serial):
    if serial and not EMULATOR.fullmatch(serial):
        raise RuntimeError('Refusing a non-emulator serial.')
    candidates = [
        parts[0] for line in adb('devices').splitlines()
        if len(parts := line.split()) == 2 and parts[1] == 'device'
        and EMULATOR.fullmatch(parts[0]) and (not serial or serial == parts[0])
    ]
    if len(candidates) != 1:
        raise RuntimeError('Select one online Android emulator with --serial.')
    serial = candidates[0]
    if not any(adb('-s', serial, 'shell', 'getprop', prop).strip() == '1'
               for prop in ('ro.kernel.qemu', 'ro.boot.qemu')):
        raise RuntimeError('Refusing a device without a QEMU property.')
    return serial


def app_nodes(serial):
    # Force a PTY in CI so /dev/tty streams the hierarchy directly into memory.
    raw = adb('-s', serial, 'shell', '-tt', '-n', 'uiautomator', 'dump', '/dev/tty')
    start, end = raw.find('<hierarchy'), raw.rfind('</hierarchy>')
    if start < 0 or end < start:
        return []
    try:
        root = ET.fromstring(raw[start:end + len('</hierarchy>')])
    except ET.ParseError:
        return []
    return [node for node in root.iter('node') if node.get('package') == PACKAGE]


def bounds(node):
    match = re.fullmatch(r'\[(\d+),(\d+)\]\[(\d+),(\d+)\]', node.get('bounds', ''))
    if match:
        x, y, right, bottom = map(int, match.groups())
        if x < right and y < bottom:
            return x, y, right, bottom
    return None


def find(nodes, label):
    for node in nodes:
        text = node.get('text', '') + node.get('content-desc', '')
        if label in ''.join(text.split()) and node.get('enabled') != 'false':
            if box := bounds(node):
                return box
    return None


def smoke(serial):
    launch = adb('-s', serial, 'shell', 'am', 'start', '-W', '-n',
                 PACKAGE + '/.MainActivity', timeout=30)
    if 'Status: ok' not in launch:
        raise RuntimeError('MainActivity did not launch successfully.')

    deadline = time.monotonic() + 75
    setup = tapped = False
    scrolls = 0
    while time.monotonic() < deadline:
        nodes = app_nodes(serial)
        if tapped:
            if find(nodes, '连接CloudflareWorker'):
                print('Android launch, vault setup, and Worker connection dialog passed.')
                return
        else:
            setup = setup or find(nodes, '创建个人保险箱') is not None
            button = find(nodes, '打开已有的Cloudflare保险箱')
            if setup and button:
                x, y, right, bottom = button
                adb('-s', serial, 'shell', 'input', 'tap',
                    str((x + right) // 2), str((y + bottom) // 2))
                tapped = True
            elif setup and nodes and scrolls < 3 and (screen := bounds(nodes[0])):
                # The entry point can be below the fold on small phones.
                x, y, right, bottom = screen
                middle = str((x + right) // 2)
                offset = (bottom - y) // 4
                adb('-s', serial, 'shell', 'input', 'swipe', middle, str(bottom - offset),
                    middle, str(y + offset), '400')
                scrolls += 1
        time.sleep(1)
    stage = 'Worker dialog' if tapped else 'Worker entry' if setup else 'fresh vault setup'
    raise RuntimeError(f'Timed out waiting for {stage}.')


def test_profile(serial):
    """Use Android's test profile owner command only on our newly-created CI AVD."""
    run_id = os.environ.get('GITHUB_RUN_ID', '')
    attempt = os.environ.get('GITHUB_RUN_ATTEMPT', '')
    if (os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('RUNNER_OS') != 'Linux'
            or os.environ.get('RUNNER_ENVIRONMENT') != 'github-hosted'
            or not run_id.isdigit() or not attempt.isdigit() or serial != 'emulator-5554'
            or adb('-s', serial, 'emu', 'avd', 'name').splitlines()[:1]
            != [f'mixiang-ci-{run_id}-{attempt}']):
        raise RuntimeError('The privacy check requires a fresh GitHub-hosted CI emulator.')

    def shell(*args):
        return adb('-s', serial, 'shell', *args)

    manifest = shell('dumpsys', 'package', PACKAGE)
    for component in ('.MixiangAutofillService', '.PrivacyAdmin', '.ExpiryWidget'):
        if component not in manifest:
            raise RuntimeError(f'APK component missing: {component}.')
    print('Autofill, privacy administrator, and widget registered.', flush=True)

    def check_fixture(hidden):
        expected = 'true' if hidden else 'false'
        for _ in range(12):
            info = shell('dumpsys', 'package', FIXTURE)
            if re.search(rf'User 0:.*\binstalled=true\b.*\bhidden={expected}\b', info):
                return
            time.sleep(0.5)
        raise RuntimeError(f'Fixture did not reach hidden={expected}.')

    check_fixture(False)
    if shell('am', 'get-current-user').strip() != '0':
        raise RuntimeError('Expected the initial user of the disposable emulator.')
    result = shell('dpm', 'set-profile-owner', '--user', '0', PACKAGE + '/.PrivacyAdmin')
    if 'Success' not in result:
        raise RuntimeError('The test emulator refused profile owner provisioning.')
    print('Test profile owner ready.', flush=True)

    def tap(box):
        left, top, right, bottom = box
        shell('input', 'tap', str((left + right) // 2), str((top + bottom) // 2))
        time.sleep(0.4)

    def locate(stage, *, label='', field=None, scroll=0, click=False, attempts=7):
        label = ''.join(label.split())
        for attempt in range(attempts):
            nodes = app_nodes(serial)
            if field is not None:
                fields = [bounds(node) for node in nodes
                          if node.get('class') == 'android.widget.EditText' and bounds(node)]
                if len(fields) > field:
                    return fields[field]
            else:
                for node in nodes:
                    text = ''.join((node.get('text') or node.get('content-desc') or '').split())
                    match = label == text or (label in text and (
                        not click or node.get('clickable') == 'true'))
                    if match and node.get('enabled') != 'false' and bounds(node):
                        if click:
                            tap(bounds(node))
                        return bounds(node)
            if attempt == 2:
                # Report only known interface states. Never log any field values,
                # generated recovery material or the raw UI dump.
                known = ('创建个人保险箱', '请输入主密码', '两次输入', '保存恢复密钥',
                         '我已保存', '我的平台', '设置开启密码', '设置', '应用隐藏',
                         '启用应用隐藏', '选择应用', '恢复显示', '重新检查授权', '未提供此功能',
                         '无法', '暂时', '失败', '请检查', '需要', '本次输入未采用')
                flags = [title for title in known if find(nodes, title)]
                print(f'Waiting for {stage}. App nodes={len(nodes)}, known labels={flags}.')
            if attempt > 0 and scroll and nodes and (screen := bounds(nodes[0])):
                x, y, right, bottom = screen
                center = str((x + right) // 2)
                offset = (bottom - y) // 4
                shell('input', 'swipe', center, str(bottom - offset), center,
                      str(y + offset), '350')
                scroll -= 1
            time.sleep(0.5)
        raise RuntimeError(f'Android privacy check failed at {stage}.')

    def enter(index, value):
        tap(locate('local input field', field=index))
        time.sleep(0.6)
        shell('input', 'text', value)
        time.sleep(0.5)
        if value != '/privacy' and 'mInputShown=true' in shell('dumpsys', 'input_method'):
            shell('input', 'keyevent', 'KEYCODE_BACK')

    def password_pair():
        password = secrets.token_hex(8)
        enter(0, password)
        enter(1, password)

    locate('dismiss Worker prompt', label='取消', click=True)
    locate('main form', label='创建个人保险箱')
    password_pair()
    locate('create local vault', label='创建保险箱', click=True, scroll=2)
    locate('finish local setup', label='我已保存', click=True, scroll=2, attempts=15)
    print('Disposable local vault created.')
    locate('open library', label='我的平台')
    enter(0, '/privacy')
    locate('private menu password setup', label='设置开启密码')
    password_pair()
    locate('save menu password', label='保存', click=True, scroll=1)
    time.sleep(5)  # Let the confirmation snackbar clear the navigation bar.
    locate('settings tab', label='设置', click=True)
    locate('local privacy entry', label='应用隐藏', scroll=5, click=True)
    print('Local vault setup and /privacy menu passed.', flush=True)
    locate('enable privacy', label='启用应用隐藏', click=True)
    locate('empty initial selection', label='已选择 0 个应用')
    locate('application picker', label='选择应用', click=True)
    locate('select test fixture', label=FIXTURE, scroll=2, click=True)
    locate('save fixture selection', label='保存', click=True)
    locate('single fixture selection', label='已选择 1 个应用')
    locate('hide fixture', label='隐藏所选应用', click=True)
    try:
        check_fixture(True)
        print('Android reports the test fixture is hidden.')
    finally:
        locate('restore fixture', label='恢复显示', scroll=2, click=True)
    check_fixture(False)
    print('Disposable fixture hidden and restored through Android policy.', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--serial', default=os.environ.get('ANDROID_SERIAL'))
    try:
        device = select_emulator(parser.parse_args().serial)
        smoke(device)
        if os.environ.get('MIXIANG_ANDROID_PRIVACY_SMOKE') == '1':
            test_profile(device)
    except RuntimeError as error:
        sys.exit(str(error))
