"""Create per-device bearer tokens locally. Only their digests go to Wrangler."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import secrets
import stat
import sys

DEFAULT = Path.home() / '.config' / 'mixiang-sync' / 'devices.json'


def initialize(path):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    tokens = {name: secrets.token_hex(32) for name in ('iPhone', 'Mac', 'Windows', 'Android')}
    # Exclusive creation protects an existing installation from accidental rotation.
    with os.fdopen(os.open(path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600),
                   'w', encoding='utf-8') as out:
        json.dump(tokens, out, indent=2)
        out.write('\n')
    print(f'设备令牌已写入 {path}，请妥善保管。', file=sys.stderr)


def hashes(path):
    if os.name == 'posix' and stat.S_IMODE(path.stat().st_mode) & 0o077:
        raise ValueError('请先将令牌文件权限限制为 600。')
    devices = json.loads(path.read_text(encoding='utf-8'))
    if not isinstance(devices, dict) or not 1 <= len(devices) <= 32:
        raise ValueError('需要 1 至 32 个设备令牌。')
    tokens = list(devices.values())
    if not all(isinstance(t, str) and re.fullmatch('[0-9a-f]{64}', t) for t in tokens):
        raise ValueError('令牌格式无效。')
    if len(set(tokens)) != len(tokens):
        raise ValueError('每台设备应有不同的令牌。')
    return [hashlib.sha256(t.encode('ascii')).hexdigest() for t in tokens]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['init', 'hashes'])
    parser.add_argument('--file', type=Path, default=DEFAULT)
    args = parser.parse_args()
    path = args.file.expanduser().absolute()
    if path.resolve().is_relative_to(Path(__file__).resolve().parents[2]):
        parser.error('请在仓库外保存设备令牌。')
    try:
        if args.action == 'init':
            initialize(path)
        else:
            print(json.dumps(hashes(path), separators=(',', ':')))
    except FileExistsError:
        parser.error('令牌文件已存在，未覆盖。')
    except (OSError, ValueError) as exc:
        parser.error(str(exc))


if __name__ == '__main__':
    main()
