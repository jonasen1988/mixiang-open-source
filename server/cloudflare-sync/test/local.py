"""Run the Worker locally with throwaway R2, SQLite and four random tokens."""
import argparse
import hashlib
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import secrets
import shutil
import signal
import socket
import subprocess
import tempfile
import time
import urllib.error
import urllib.request
import uuid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
TOKENS = [secrets.token_hex(32) for _ in range(4)]


def sha(data):
    return hashlib.sha256(data).hexdigest()


def free_port():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        return sock.getsockname()[1]


def run(work, r2):
    port = free_port()
    url = f'http://127.0.0.1:{port}'
    for name in ('worker.mjs', 'wrangler.toml'):
        shutil.copyfile(HERE.parent / name, work / name)
    if r2:
        with (work / 'wrangler.toml').open('a') as f:
            f.write('\n[[r2_buckets]]\nbinding = "NODES"\nbucket_name = "mixiang-sync-test"\n')
    print('Storage:', 'private R2 + SQLite' if r2 else 'SQLite')
    config = json.dumps([sha(t.encode()) for t in TOKENS])
    (work / '.dev.vars').write_text(f"SYNC_DEVICES='{config}'\n")
    env = {k: v for k, v in os.environ.items() if not k.startswith(('CLOUDFLARE_', 'CF_'))}
    env.update(WRANGLER_SEND_METRICS='false', CI='true')
    with (work / 'worker.log').open('w') as log:
        server = subprocess.Popen([
            'wrangler', 'dev', '--local', '--ip', '127.0.0.1', '--port', str(port),
            '--inspector-port', str(free_port()), '--log-level', 'error',
        ], cwd=work, env=env, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    try:
        client = urllib.request.build_opener(urllib.request.ProxyHandler({}))

        def call(path, method='GET', body=None, token=TOKENS[0], status=200):
            headers = {'Authorization': 'Bearer ' + token} if token else {}
            if isinstance(body, dict):
                headers['Content-Type'] = 'application/json'
                body = json.dumps(body).encode()
            elif body is not None:
                headers['Content-Type'] = 'application/octet-stream'
            req = urllib.request.Request(url + '/v1/' + path, body, headers, method=method)
            try:
                reply = client.open(req, timeout=10)
            except urllib.error.HTTPError as err:
                reply = err
            with reply:
                result = reply.read()
                allowed = status if isinstance(status, tuple) else (status,)
                assert reply.status in allowed, (method, path, reply.status, status, result[:120])
                assert reply.headers.get('Cache-Control') == 'no-store'
                return json.loads(result) if reply.headers.get_content_type() == 'application/json' else result

        for _ in range(100):
            if server.poll() is not None:
                raise RuntimeError('Worker stopped during startup')
            try:
                call('head', token=None, status=401)
                break
            except urllib.error.URLError:
                time.sleep(0.2)
        else:
            raise RuntimeError('Worker startup timed out')
        call('head', token=secrets.token_hex(32), status=401)
        assert call('head') == {'head': 0, 'vault': None}
        print('Worker ready. Running four clients against empty local storage.')
        subprocess.run(['flutter', 'test', '--no-pub', '-r', 'expanded',
                        str((HERE / 'four_clients_test.dart').relative_to(ROOT))],
                       cwd=ROOT, check=True, timeout=330,
                       env={**env, 'MIXIANG_TEST_URL': url, 'MIXIANG_TEST_TOKENS': ','.join(TOKENS)})
        print('Checking the HTTP contract…')
        protocol(call)
    except Exception:
        print((work / 'worker.log').read_text()[-1200:])
        raise
    finally:
        if server.poll() is None:
            os.killpg(server.pid, signal.SIGTERM)
            server.wait(timeout=10)


def protocol(call):
    state = call('head')
    base, vault = state['head'], state['vault']
    assert base > 1
    page = call(f'changes?after=0&through={base}&limit=1')
    first, = page['hashes']
    assert page['next'] == 1
    raw = call('nodes/' + first)
    assert sha(raw) == first
    call('nodes/' + first, token=None, status=401)
    call('nodes/' + first, 'PUT', raw, token=None, status=401)
    call('commit', 'POST', {}, token=None, status=401)
    call('nodes/' + first, 'PUT', raw + b' ', status=422)
    call('changes?through=1&after=2', status=400)
    call(f'changes?through={base + 1}', status=409)
    assert call('nodes/' + first) == raw
    # Synthetic envelopes below exercise transport only. They have no valid MAC
    # and are never fed back into the four real clients.
    slot = 'record-' + str(uuid.uuid4())

    def fixture(label, parents=None, scope=vault, status=200):
        data = [1, scope, slot, parents or [], label, None, 'A' * 43 + '=']
        encoded = json.dumps(data, separators=(',', ':')).encode()
        key = sha(encoded)
        call('nodes/' + key, 'PUT', encoded, status=status)
        return key

    def publish(keys, head=base, status=200):
        return call('commit', 'POST', {'vault': vault, 'base': head, 'hashes': keys}, status=status)

    fixture('foreign', scope=str(uuid.uuid4()), status=409)
    a, b = fixture('a'), fixture('b')
    assert a == fixture('a')
    call('nodes/' + a, status=404)
    publish([a, a], status=400)
    publish([a, '0' * 64], status=409)
    child = fixture('child', parents=[a])
    publish([child], status=409)
    assert call('head') == state
    call('nodes/' + a, status=404)
    with ThreadPoolExecutor(max_workers=2) as pool:
        attempts = list(pool.map(lambda key: publish([key], status=(200, 409)), [a, b]))
    assert sum(r.get('error') == 'stale_base' for r in attempts) == 1
    winner, other = (a, b) if 'error' not in attempts[0] else (b, a)
    # Lost response: retry must not increment the cursor again.
    assert publish([winner]) == {'head': base + 1}
    assert publish([other, child], base + 1) == {'head': base + 3}
    call(f'changes?after=0&through={base + 2}', status=409)
    assert call(f'changes?after=1&through={base}')['next'] == base
    delta = call(f'changes?after={base}&through={base + 3}')
    assert delta['hashes'] == [winner, other, child]
    assert sha(call('nodes/' + child)) == child
    # Cross multiple SQLite BLOB rows and verify exact byte order on read.
    large = fixture('x' * (1100 * 1024))
    call('nodes/' + large, status=404)
    assert publish([large], base + 3) == {'head': base + 4}
    assert sha(call('nodes/' + large)) == large
    print(f'Passed: {base} real revisions, authorization, digest, isolation, atomic batches, '
          'concurrent writers, idempotent retry and stable pagination.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--r2', action='store_true', help='use simulated R2 for encrypted nodes')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='mixiang-sync-') as folder:
        run(Path(folder), args.r2)
