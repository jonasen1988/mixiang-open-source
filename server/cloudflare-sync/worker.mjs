// Single-owner service. The Worker never receives a vault key or verifies
// the vault MAC. Every reader must authenticate the entire graph locally.
import { DurableObject } from 'cloudflare:workers';

const HASH = /^[a-f0-9]{64}$/;
const UUID = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/;
const MAX_BATCH = 4096;
const PART_SIZE = 512 * 1024;
const encoder = new TextEncoder();
const noStore = { 'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff' };
const json = (body, status = 200) => Response.json(body, { status, headers: noStore });
const error = (code, status) => json({ error: code }, status);
const isHash = value => typeof value === 'string' && HASH.test(value);
const isUUID = value => typeof value === 'string' && UUID.test(value);
const isCursor = n => Number.isSafeInteger(n) && n >= 0;

async function digest(bytes) {
  const hash = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes));
  return Array.from(hash, b => b.toString(16).padStart(2, '0')).join('');
}

async function authorized(request, env) {
  const token = /^Bearer ([0-9a-f]{64})$/.exec(request.headers.get('Authorization') ?? '');
  if (!token) return false;
  let devices;
  try { devices = JSON.parse(env.SYNC_DEVICES); } catch { return false; }
  if (!Array.isArray(devices) || !devices.length || devices.length > 32 ||
      !devices.every(isHash)) return false;
  const actual = encoder.encode(await digest(encoder.encode(token[1])));
  let accepted = 0;
  for (const expected of devices) {
    accepted |= crypto.subtle.timingSafeEqual(actual, encoder.encode(expected));
  }
  return accepted === 1;
}

function parse(bytes) {
  try { return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes)); }
  catch { return null; }
}

// Inspect only the outer format. Persist the exact bytes, never a re-encoding.
function metadata(node) {
  if (!Array.isArray(node) || node.length !== 7) return null;
  const [version, vault, slot, parents, payload, source, tag] = node;
  if (version !== 1 || !isUUID(vault) || typeof slot !== 'string' ||
      !(slot === 'header' || (slot.startsWith('record-') && isUUID(slot.slice(7)))) ||
      !Array.isArray(parents) || parents.length > 1024 ||
      !parents.every((hash, i) => isHash(hash) && (!i || parents[i - 1] < hash)) ||
      !((typeof payload === 'string' && source === null) ||
        (payload === null && isHash(source))) ||
      typeof tag !== 'string' || !/^[a-zA-Z0-9+/]{43}=$/.test(tag)) return null;
  if (slot === 'header' && payload !== null) {
    try {
      const header = JSON.parse(payload);
      if (header.id !== vault || header.format !== 1 || !isCursor(header.revision)) return null;
    }
    catch { return null; }
  }
  return { vault, slot, parents, source };
}

export class VaultIndex extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    this.sql.exec(`CREATE TABLE IF NOT EXISTS nodes (
      hash TEXT PRIMARY KEY, vault TEXT NOT NULL, slot TEXT NOT NULL,
      parents TEXT NOT NULL, source TEXT, seq INTEGER UNIQUE
    )`);
    this.sql.exec(`CREATE TABLE IF NOT EXISTS chunks (
      hash TEXT NOT NULL, part INTEGER NOT NULL, bytes BLOB NOT NULL,
      PRIMARY KEY(hash, part)
    )`);
    this.sql.exec(`CREATE TABLE IF NOT EXISTS batches (
      head INTEGER PRIMARY KEY, vault TEXT NOT NULL, fingerprint TEXT NOT NULL
    )`);
  }

  head() {
    const [row] = this.sql.exec('SELECT head, vault FROM batches ORDER BY head DESC LIMIT 1').toArray();
    return row ?? { head: 0, vault: null };
  }

  stage(hash, node) {
    const { vault } = this.head();
    if (vault && vault !== node.vault) return false;
    this.sql.exec(`INSERT OR IGNORE INTO nodes(hash, vault, slot, parents, source)
      VALUES (?, ?, ?, ?, ?)`, hash, node.vault, node.slot, JSON.stringify(node.parents), node.source);
    return true;
  }

  // Write the pending metadata and all parts in one local transaction.
  stageLocal(hash, node, raw) {
    return this.ctx.storage.transactionSync(() => {
      if (!this.stage(hash, node)) return false;
      if (this.sql.exec('SELECT 1 FROM chunks WHERE hash = ? LIMIT 1', hash).toArray().length) {
        return true;
      }
      for (let offset = 0; offset < raw.byteLength; offset += PART_SIZE) {
        this.sql.exec('INSERT INTO chunks(hash, part, bytes) VALUES (?, ?, ?)',
          hash, offset / PART_SIZE, raw.slice(offset, offset + PART_SIZE));
      }
      return true;
    });
  }

  readLocal(hash) {
    if (!this.readable(hash)) return null;
    const parts = this.sql.exec('SELECT bytes FROM chunks WHERE hash = ? ORDER BY part', hash).toArray();
    if (!parts.length) throw new Error('missing bytes');
    const buffer = new Uint8Array(parts.reduce((sum, p) => sum + p.bytes.byteLength, 0));
    let offset = 0;
    for (const part of parts) {
      buffer.set(new Uint8Array(part.bytes), offset);
      offset += part.bytes.byteLength;
    }
    return buffer.buffer;
  }

  readable(hash) {
    return this.sql.exec('SELECT 1 FROM nodes WHERE hash = ? AND seq IS NOT NULL', hash).toArray().length === 1;
  }

  changes(after, through, limit) {
    // A frozen upper bound must be an actual commit boundary.
    if (through && !this.sql.exec('SELECT 1 FROM batches WHERE head = ?', through).toArray().length) {
      return null;
    }
    const rows = this.sql.exec(`SELECT hash FROM nodes
      WHERE seq > ? AND seq <= ? ORDER BY seq LIMIT ?`, after, through, limit).toArray();
    return { through, next: after + rows.length, hashes: rows.map(row => row.hash) };
  }

  publish(vault, base, hashes, fingerprint) {
    // All node writes finished before this call. No await or remote I/O in the
    // visibility transaction. A failed validation leaves every sequence intact.
    return this.ctx.storage.transactionSync(() => {
      const [last] = this.sql.exec('SELECT * FROM batches ORDER BY head DESC LIMIT 1').toArray();
      let head = last?.head ?? 0;
      if (last && last.vault !== vault) return { error: 'foreign_vault' };
      if (last?.fingerprint === fingerprint) return { head };
      if (base !== head) return { error: 'stale_base', head };

      const pending = new Set(hashes);
      const find = hash => this.sql.exec('SELECT * FROM nodes WHERE hash = ?', hash).toArray()[0];
      const fresh = [];
      let hasHeader = head !== 0;
      for (const hash of hashes) {
        const node = find(hash);
        if (!node || node.vault !== vault) return { error: 'missing_node' };
        if (node.seq !== null) continue;
        const parents = JSON.parse(node.parents);
        for (const parent of parents) {
          const dependency = find(parent);
          if (!dependency || dependency.vault !== vault || dependency.slot !== node.slot ||
              (dependency.seq === null && !pending.has(parent))) return { error: 'missing_parent' };
        }
        if (node.source !== null) {
          const source = find(node.source);
          if (!source || source.vault !== vault ||
              (source.seq === null && !pending.has(node.source))) return { error: 'missing_source' };
          if (parents.length) {
            if (source.slot !== node.slot || (source.source && JSON.parse(source.parents).length)) {
              return { error: 'invalid_join' };
            }
          } else if (node.slot === 'header' || source.slot === 'header') {
            return { error: 'invalid_copy' };
          }
        }
        if (node.slot === 'header' && !node.source) hasHeader = true;
        fresh.push(hash);
      }
      if (!hasHeader) return { error: 'missing_header' };
      if (!fresh.length) return { head };
      for (const hash of fresh) {
        this.sql.exec('UPDATE nodes SET seq = ? WHERE hash = ?', ++head, hash);
      }
      this.sql.exec('INSERT INTO batches(head, vault, fingerprint) VALUES (?, ?, ?)', head, vault, fingerprint);
      return { head };
    });
  }
}

function cursor(params, name, fallback) {
  const value = params.get(name);
  if (value === null) return fallback;
  if (!/^(0|[1-9][0-9]*)$/.test(value) || params.getAll(name).length !== 1) return NaN;
  return Number(value);
}

async function handle(request, env) {
  const url = new URL(request.url);
  if (url.protocol !== 'https:' && url.hostname !== '127.0.0.1') return error('https_required', 400);
  if (!await authorized(request, env)) return error('unauthorized', 401);
  const index = env.INDEX.getByName('vault-v1');
  const method = request.method;
  const path = url.pathname;
  if (method === 'GET' && path === '/v1/head') return json(await index.head());
  if (method === 'GET' && path === '/v1/changes') {
    const after = cursor(url.searchParams, 'after', 0);
    const through = cursor(url.searchParams, 'through');
    const limit = cursor(url.searchParams, 'limit', 128);
    if (![after, through, limit].every(isCursor) || through < after || limit < 1 || limit > 256) {
      return error('bad_cursor', 400);
    }
    const page = await index.changes(after, through, limit);
    return page ? json(page) : error('unknown_head', 409);
  }

  const hash = /^\/v1\/nodes\/([0-9a-f]{64})$/.exec(path)?.[1];
  if (method === 'GET' && hash) {
    let body;
    if (env.NODES) {
      if (!await index.readable(hash)) return error('not_found', 404);
      const object = await env.NODES.get('v1/' + hash);
      if (!object) return error('storage_unavailable', 503);
      body = object.body;
    } else {
      body = await index.readLocal(hash);
      if (body === null) return error('not_found', 404);
    }
    return new Response(body, {
      headers: { ...noStore, 'Content-Type': 'application/octet-stream', 'ETag': '"' + hash + '"' },
    });
  }

  const staging = method === 'PUT' && hash;
  if (!staging && !(method === 'POST' && path === '/v1/commit')) return error('not_found', 404);
  const length = Number(request.headers.get('Content-Length'));
  if (!Number.isSafeInteger(length) || length <= 0) return error('length_required', 411);
  const maxNode = (env.NODES ? 32 : 8) * 1024 * 1024;
  if (length > (staging ? maxNode : 320 * 1024)) return error('too_large', 413);
  if (request.headers.has('Content-Encoding')) return error('unsupported_encoding', 415);
  const type = request.headers.get('Content-Type')?.split(';')[0].trim().toLowerCase();
  if (type !== (staging ? 'application/octet-stream' : 'application/json')) return error('bad_content_type', 415);
  const raw = await request.arrayBuffer();
  if (raw.byteLength !== length) return error('size_mismatch', 400);
  if (staging) {
    if (await digest(raw) !== hash) return error('hash_mismatch', 422);
    const node = metadata(parse(raw));
    if (!node) return error('bad_node', 422);
    if (!env.NODES) {
      if (!await index.stageLocal(hash, node, raw)) return error('foreign_vault', 409);
      return json({ hash });
    }
    const { vault } = await index.head();
    if (vault && vault !== node.vault) return error('foreign_vault', 409);
    await env.NODES.put('v1/' + hash, raw, { onlyIf: { etagDoesNotMatch: '*' }, sha256: hash });
    if (!await index.stage(hash, node)) return error('foreign_vault', 409);
    return json({ hash });
  }

  const { vault, base, hashes } = parse(raw) ?? {};
  if (!isUUID(vault) || !isCursor(base) || !Array.isArray(hashes) ||
      !hashes.length || hashes.length > MAX_BATCH || !hashes.every(isHash) ||
      new Set(hashes).size !== hashes.length) return error('bad_commit', 400);
  const fingerprint = await digest(encoder.encode(JSON.stringify([vault, base, hashes])));
  const result = await index.publish(vault, base, hashes, fingerprint);
  return json(result, result.error ? 409 : 200);
}

export default {
  async fetch(request, env) {
    try { return await handle(request, env); }
    catch { return error('temporarily_unavailable', 503); }
  },
};
