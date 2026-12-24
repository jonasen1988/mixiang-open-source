# 秘箱 iPhone 设备登记

本服务随秘箱公开源码提供，仅限非商业用途。分发时请附上 [许可证](../../LICENSE) 和 [版权声明](../../NOTICE)。

这是自托管的可选工具，供开发者在发放开发签名的 iPhone 安装包前登记测试设备。运行秘箱本身不依赖它。以下示例域名需替换为你管理的 HTTPS 域名。

在待登记的 iPhone 上用 Safari 打开部署后的 `/device-registration/` 页面，按网页说明下载描述文件。在系统设置中确认安装后，返回 Safari 查看并复制本机 UDID。应用签名和安装另行处理。

## 部署

服务需要 Python 3、OpenSSL 和 HTTPS 反向代理。启用 --public-guide 后，教程使用固定地址，可分享给多台 iPhone。

```sh
python3 udid.py --origin https://enroll.example.com --port 8094 --public-guide
```

省略 `--public-guide` 即可使用单设备模式。控制台会输出一个 15 分钟有效、只能成功登记一台设备的邀请链接。

服务监听回环地址。可在 Nginx 的 HTTPS server 中代理登记路径。

```nginx
location ^~ /device-registration/ {
    access_log off;
    error_log /dev/null;
    client_max_body_size 64k;
    client_body_buffer_size 64k;
    proxy_pass http://127.0.0.1:8094;
}
```

建议在反向代理中按来源 IP 限制请求速率。服务最多同时保留 128 个登记会话，每个会话带有单独的回调地址、随机挑战和 Safari Cookie。登记须在 15 分钟内完成，结果保存在进程内存中 10 分钟。验证成功后，服务以 HTTP 301 引导手机返回本站私密结果页，有效期内重复提交相同的设备和挑战值将得到相同链接。Safari 也可通过最初打开教程时的 Cookie 查看结果。若界面仍显示安装失败，原标签页会显示等待回传或具体的校验错误。登记服务的运行日志仅含处理阶段和固定错误类别，不含标识、请求路径或 Cookie。请只转发公网教程入口。

登记描述文件未签名，仅请求 UDID。回调检查 CMS 签名完整性、挑战和标识格式。默认模式未验证回调证书的签发方，因此返回值仅适合手动登记设备，不作为登录凭据。若需要校验签发方，可指定与目标设备兼容的 Apple 设备证书信任链 `--device-ca /path/to/bundle.pem`。[Apple Profile Service 文档](https://developer.apple.com/library/archive/documentation/NetworkingInternet/Conceptual/iPhoneOTAConfiguration/profile-service/profile-service.html)
