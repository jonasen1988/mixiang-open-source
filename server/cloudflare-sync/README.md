# Cloudflare 同步原型

[四端接入设计](../../docs/Cloudflare四端同步设计.md) · [Worker](worker.mjs) · [测试用 Dart 传输实现](test/four_clients_test.dart)

一套部署只管理一个个人保险箱，适合自托管验证。默认关闭公开的 workers.dev 和预览地址。仓库没有预设令牌、云端账户或可供直接使用的公共服务器。请只用合成数据验证原型。

## 本地验证

使用 macOS 或 Linux、Flutter 3.47.4、Python 3.10+、Node.js 和 Wrangler 4。原型在 Node.js 24、Wrangler 4.45.3 上验证。确保 `flutter`、`python3` 和 `wrangler` 在 PATH 中。从项目根目录运行以下命令。

```sh
flutter pub get --enforce-lockfile
python3 server/cloudflare-sync/test/local.py
```

脚本复制 Worker 到临时目录，启动仅监听回环地址的 Wrangler 本地运行时，生成四个临时设备令牌，并在退出时清理进程与数据。它使用模拟的 R2 和 SQLite 存储，无需访问个人 Cloudflare 资源。

第一阶段使用四个独立目录运行应用的 VaultController，覆盖真实主密码派生、加密记录、暂存后断网重试、分页、新设备导入、跨片录音、离线冲突和删除。第四个实例还会使用建库时传入的手动密钥重设主密码，第一台设备同步后用新主密码解锁并核对录音内容。第二阶段使用额外的合成协议数据验证未授权访问、摘要不匹配、异库上传、提交竞争、批次可见性、固定版本分页和幂等重试。这些合成协议数据不用于真实解锁。

检查 Worker 打包与绑定时，在本目录运行 `wrangler deploy --dry-run`。此命令只检查打包。没有在真实 Cloudflare 账户部署或做容量测试。

## 资源与凭据

- 每份 [wrangler.toml](wrangler.toml) 绑定一个私有 R2 桶 `NODES` 和一个使用 SQLite 的 Durable Object 命名空间 `INDEX`。隔离开发与生产的绑定，禁止公开访问存储桶，不给已提交对象添加过期规则。
- 设备令牌为独立随机的 32 字节，编码成 64 个小写十六进制字符。请求头为 `Authorization: Bearer <token>`。Worker Secret `SYNC_DEVICES` 是长度 1 至 32 的 JSON 数组，各项为令牌文本 UTF-8 字节的 SHA-256 小写十六进制摘要。客户端持有原始令牌。缺失或错误的配置一律拒绝访问。
- 令牌由部署者通过安全渠道分发。不得通过 URL、仓库、备份、CI 参数或聊天消息传递。测试脚本只将随机测试值送入临时本地进程。正式令牌的摘要名单使用 [Workers Secrets](https://developers.cloudflare.com/workers/configuration/secrets/) 管理，比较使用 [Workers Web Crypto](https://developers.cloudflare.com/workers/runtime-apis/web-crypto/#timingsafeequal)。
- 令牌授予对整个库的读写权限。任何获授权设备都可以尝试提交无效数据。客户端必须独立验证原始散列、库标识、认证标签、解密结果和业务依赖。服务端不能代替这些验证。第一批提交绑定库 ID。正式开放前还需要初始化授权、设备撤销、速率与用量限制、孤立暂存清理和恢复演练。

## HTTP 协议 v1

远端只允许 HTTPS。只有在 `127.0.0.1` 本地测试时使用明文 HTTP。不要跟随重定向。写请求要求准确的 `Content-Length`，不接受压缩请求体。响应均标记 `Cache-Control: no-store`。

| 方法与路径 | 参数及结果 |
| --- | --- |
| `GET /v1/head` | 空库返回 `{"vault":null,"head":0}`。首次提交后包含保险箱 UUID 及末尾序号。 |
| `GET /v1/changes?after=0&through=11&limit=3` | 读取 `(after, through]` 范围的散列，返回 `through`、`next`、`hashes`。下一页将 `after` 设为 `next`。`through` 必须是 0 或已提交的批次末尾，页大小 1–256，默认 128。 |
| `GET /v1/nodes/<hash>` | 返回已发布节点的准确字节。暂存和不存在的节点都返回 404。 |
| `PUT /v1/nodes/<hash>` | `application/octet-stream`，正文为一个完整节点的原始 UTF-8 字节，最多 32 MiB。路径值为正文的 SHA-256 小写十六进制。重复上传只保留一份。 |
| `POST /v1/commit` | `application/json`，最多 320 KiB。必填 `vault`、`base`、`hashes`。清单含 1–4096 个不同的散列，顺序决定新增节点的序号。成功返回新 `head`。 |

节点格式与 [Dart 解析器](../../lib/vault/vault_folder.dart) 一致，外层数组形如 `[1, vaultId, slot, parents, payload, source, tag]`。每个节点最多有 1024 个父节点。原型使用内存校验单个节点，32 MiB 是协议上限，不代表在线并发内存验收通过。首次同步超出单批上限时，应停止并提示用户。后续版本需提供多请求暂存清单和一次性发布完整快照的能力。

```json
{
  "base": 0,
  "vault": "00000000-0000-4000-8000-000000000001",
  "hashes": ["0000000000000000000000000000000000000000000000000000000000000000"]
}
```

上例仅展示结构。实际值必须来自当前保险箱与已上传节点。服务端先写入 R2，再登记暂存索引。提交只在 SQLite 事务中完成，事务检查首次头部、已登记的散列、父节点和来源依赖。若 R2 写入成功但登记失败，设备可以按相同散列重试。未发布的对象可能占用空间，原型没有自动清理。

| 响应 | 客户端行为 |
| --- | --- |
| 400 / 411 / 413 / 415 / 422 | 检查请求格式、长度、大小、编码或节点摘要，不自动跳过错误节点。 |
| 401 | 停止同步，提示重新授权。 |
| 409 `stale_base` | 重新读取最新完整批次，合并并提交。重试最近一批相同内容会返回原结果。 |
| 409 `foreign_vault` | 保持当前本机库不变，要求明确选择同步空间。 |
| 409 `unknown_head` | 停止推进游标，排查回退或服务地址变化。 |
| 409 缺失节点或依赖 | 核对暂存清单，补齐后重试。仅暂存的依赖也必须包含在同一批中。 |
| 503 或连接超时 | 保留待办，支持退避重试。若上一次提交结果未知，先重新读取远端。 |
