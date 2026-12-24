"""Check an installed release APK on a fresh, unlocked Android test emulator.

Run python3 scripts/android_smoke.py [--serial emulator-5554] with adb on PATH.
The check never installs or clears an app, types credentials, or contacts a Worker.
"""

import argparse
import os
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET


PACKAGE = 'org.example.mixiang'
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


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--serial', default=os.environ.get('ANDROID_SERIAL'))
    try:
        smoke(select_emulator(parser.parse_args().serial))
    except RuntimeError as error:
        sys.exit(str(error))
