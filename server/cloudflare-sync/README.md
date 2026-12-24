# 秘箱 Cloudflare 同步服务

本服务随秘箱公开源码提供，仅限非商业用途。分发时请附上 [许可证](../../LICENSE) 和 [版权声明](../../NOTICE)。

[四端使用说明](../../README.zh-CN.md#cloudflare-四端同步) · [架构与限制](../../docs/Cloudflare四端同步设计.md) · [服务端](worker.mjs) · [Dart 客户端](../../lib/vault/vault_worker.dart)

一套部署服务一个个人保险箱。默认在同一个 SQLite Durable Object 里保存索引和加密分片，不需要开通 R2。每台设备使用独立的令牌。仓库没有预置任何个人地址、令牌或云端账号。上线前请先用合成数据在独立的测试服务中验证，再为实际保险箱部署一套空服务。第一个成功的提交会绑定库 ID。

## 自托管

需要 Python 3.10+、Node.js 和 Wrangler 4。以下命令适用于 macOS 或 Linux，使用前先核对 Cloudflare 账户、用量和计费设置。

1. 在项目根目录切换到服务目录，登录并核对目标账户。

   ```sh
   cd server/cloudflare-sync
   wrangler login
   wrangler whoami
   python3 devices.py init
   ```

   [devices.py](devices.py) 会在仓库外创建 `~/.config/mixiang-sync/devices.json`，为 iPhone、Mac、Windows 和 Android 各生成一个独立的随机令牌。脚本不会覆盖已有文件。需要隔离多套部署时，每次使用相同的 `--file` 参数为该部署指定独立路径。不要把文件放进 Git 或公共同步目录。

2. 编辑 [wrangler.toml](wrangler.toml)，给新服务选择独立的 `name`，先保持 `workers_dev = false` 和 `preview_urls = false`。如需私有 R2，先创建专用桶，再启用示例中的三行绑定并核对桶名。**已有数据的部署不得直接切换存储方式**，旧数据需要先迁移。

3. 在没有公网入口时先部署并设置授权名单。令牌原文保留在本机，只有摘要数组被写入 [Workers Secret](https://developers.cloudflare.com/workers/configuration/secrets/)。请检查每一步是否成功。

   ```sh
   wrangler deploy --dry-run
   wrangler deploy
   digests=$(python3 devices.py hashes) && printf '%s' "$digests" | wrangler secret put SYNC_DEVICES
   unset digests
   ```

4. 准备开放服务后，在本地配置里将 `workers_dev` 设为 `true`，或使用自己的 HTTPS 路由。再次执行 `wrangler deploy`。记下输出的最终 HTTPS 地址，无需加 `/v1`。未提供授权头时，请求 `GET /v1/head` 应返回 401。不要将带个人路由的配置提交到公共仓库。

5. 在第一台设备的「设置 → 跨平台同步」填写 HTTPS 地址和该设备的令牌。测试连接并完成首次同步后，其他设备从欢迎页打开已有保险箱。所有设备用同一个地址，各自只需一枚令牌。主密码和恢复密钥始终在客户端输入。

### 撤销与恢复

- 设备令牌为 32 个随机字节的 64 位小写十六进制文本。Worker 对收到的文本按 UTF-8 计算 SHA-256，用 [timingSafeEqual](https://developers.cloudflare.com/workers/runtime-apis/web-crypto/#timingsafeequal) 核对 1 到 32 枚已授权摘要。配置缺失或格式错误时拒绝访问。
- 撤销单台设备时，从本机 JSON 移除对应条目，重新执行第 3 步中的摘要生成及 `wrangler secret put` 命令。要撤销全部令牌，可执行 `wrangler secret delete SYNC_DEVICES`。服务端撤销只能阻止后续请求，无法清除设备已保存的数据。
- 令牌有整库读写权限，请通过安全渠道分发。不要把令牌原文放入 URL、仓库、CI 参数、日志或聊天。丢失令牌文件时可在新路径生成全新的一组令牌，替换摘要名单并在各端更新配置。服务器无法替你找回主密码或恢复密钥。
- 持有令牌的设备可能提交格式正确但无法解密的数据。客户端独立校验版本依赖、认证标签和解密结果。服务尚未内置限流、用量告警、历史压缩或暂存回收，建议自行管控访问、定期验证独立备份。

## 本地验证

在项目根目录执行。测试使用 Flutter 3.47.4、Python 3.10+、Wrangler 4.45.3。请确保工具已加入 PATH。

```sh
flutter pub get --enforce-lockfile
python3 -Bu server/cloudflare-sync/test/local.py
python3 -Bu server/cloudflare-sync/test/local.py --r2
```

脚本启动仅监听回环地址的 Wrangler，使用临时存储与合成令牌，不访问个人云端资源。[四个独立客户端](test/four_clients_test.dart)使用正式的控制器与 HTTP 传输层，覆盖断线重试、错误令牌、错误密码、跨片录音、并发冲突、删除、取消切换、恢复改密及重启。随后以合成节点检查未授权访问、散列不匹配、异库拒绝、并发提交、分页、跨分片读回和幂等重试。

## HTTP 协议 v1

远端只允许 HTTPS。只有在 `127.0.0.1` 本地测试时使用明文 HTTP。不要跟随重定向。写请求要求准确的 `Content-Length`，不接受压缩请求体。响应均标记 `Cache-Control: no-store`。

| 方法与路径 | 参数及结果 |
| --- | --- |
| `GET /v1/head` | 空库返回 `{"vault":null,"head":0}`。首次提交后包含保险箱 UUID 及末尾序号。 |
| `GET /v1/changes?after=0&through=11&limit=3` | 读取 `(after, through]` 范围的散列，返回 `through`、`next`、`hashes`。下一页将 `after` 设为 `next`。`through` 必须是 0 或已提交的批次末尾，页大小 1–256，默认 128。 |
| `GET /v1/nodes/<hash>` | 返回已发布节点的准确字节。暂存和不存在的节点都返回 404。 |
| `PUT /v1/nodes/<hash>` | `application/octet-stream`，正文为一个完整节点的原始 UTF-8 字节，SQLite 模式最多 8 MiB，R2 模式最多 32 MiB。路径值为正文的 SHA-256 小写十六进制。重复上传只保留一份。 |
| `POST /v1/commit` | `application/json`，最多 320 KiB。必填 `vault`、`base`、`hashes`。清单含 1–4096 个不同的散列，顺序决定新增节点的序号。成功返回新 `head`。 |

节点格式与 [Dart 解析器](../../lib/vault/vault_folder.dart) 一致，外层数组形如 `[1, vaultId, slot, parents, payload, source, tag]`。每个节点最多有 1024 个父节点。客户端限制整份历史最多 100000 个节点、64 MiB。服务端在内存校验节点，应在部署前验证并发和大文件的资源需求。

```json
{
  "base": 0,
  "vault": "00000000-0000-4000-8000-000000000001",
  "hashes": ["0000000000000000000000000000000000000000000000000000000000000000"]
}
```

上例仅展示结构。实际值必须来自当前保险箱与已上传节点。SQLite 模式下将 512 KiB 分片和暂存索引在同一事务中写入。R2 模式先写入私有桶，再登记暂存索引。提交只在 SQLite 事务中完成，事务检查首次头部、已登记的散列、父节点和来源依赖。若 R2 写入成功但登记失败，设备可以按相同散列重试。未发布的对象可能占用空间，当前没有自动清理。

| 响应 | 客户端行为 |
| --- | --- |
| 400 / 411 / 413 / 415 / 422 | 检查请求格式、长度、大小、编码或节点摘要，不自动跳过错误节点。 |
| 401 | 停止同步，提示重新授权。 |
| 409 `stale_base` | 重新读取最新完整批次，合并并提交。重试最近一批相同内容会返回原结果。 |
| 409 `foreign_vault` | 保持当前本机库不变，要求明确选择同步空间。 |
| 409 `unknown_head` | 停止推进游标，排查回退或服务地址变化。 |
| 409 缺失节点或依赖 | 核对暂存清单，补齐后重试。仅暂存的依赖也必须包含在同一批中。 |
| 503 或连接超时 | 保留待办，支持退避重试。若上一次提交结果未知，先重新读取远端。 |
