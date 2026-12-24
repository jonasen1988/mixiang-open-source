#!/usr/bin/env python3
"""Short-lived, opt-in iPhone UDID collection using a Profile Service payload."""
import argparse
import base64
import hashlib
import hmac
import html
import plistlib
import re
import secrets
import subprocess
import time
import uuid
from http.cookies import CookieError, SimpleCookie
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import parse_qs, urlsplit
from xml.parsers.expat import ExpatError

UDID = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{8}-[0-9a-f]{16})", re.I)
LIMIT = 65536
PREFIX = "/device-registration"
STYLE = """
:root { color-scheme: light dark; font: 17px/1.65 system-ui, sans-serif; }
body { margin: 0; color: #17251f; background: #f4f6f3; }
main { box-sizing: border-box; max-width: 39rem; margin: 0 auto; padding: 2rem 1.25rem 3rem; }
h1 { font-size: 1.65rem; line-height: 1.3; }
ol { padding-left: 1.65rem; }
li { margin: 1rem 0; padding-left: .25rem; }
li::marker { font-weight: 650; }
li p { margin: .2rem 0; }
a { color: #146448; }
.download { display: inline-block; margin-top: .45rem; padding: .55rem 1.1rem;
  color: white; background: #126247; border-radius: .65rem; font-weight: 650; text-decoration: none; }
code { display: block; padding: 1rem; overflow-wrap: anywhere; background: #fff;
  border-radius: .6rem; font-size: 1.15rem; -webkit-user-select: all; user-select: all; }
@media (prefers-color-scheme: dark) {
  body { color: #edf3ee; background: #151c18; } code { background: #253229; }
  a { color: #99e6be; } .download { background: #226c50; color: white; }
}
"""
STYLE_DIGEST = base64.b64encode(hashlib.sha256(STYLE.encode()).digest()).decode()

def profile(callback_url, challenge):
    return plistlib.dumps({
        "PayloadType": "Profile Service",
        "PayloadVersion": 1,
        "PayloadIdentifier": "org.example.mixiang.device-registration",
        "PayloadUUID": str(uuid.uuid4()).upper(),
        "PayloadDisplayName": "秘箱设备登记",
        "PayloadDescription": "你在设置中确认后，这台手机会将 UDID 发送给秘箱登记服务，并在 Safari 中显示结果。",
        "PayloadOrganization": "秘箱",
        "PayloadContent": {
            "URL": callback_url,
            "DeviceAttributes": ["UDID"],
            "Challenge": challenge,
        },
    })

# Only these fixed codes are logged or shown for a rejected device response.
ERROR_MESSAGES = {
    "invalid_signature": "服务器未能验证这台手机的回传签名。",
    "invalid_plist": "服务器已收到数据，但无法读取设备返回的信息。",
    "invalid_challenge": "设备回传的验证码与本次登记不匹配。",
    "invalid_udid": "设备回传的数据缺少有效的 UDID。",
    "invalid_length": "设备回传的数据大小异常。",
    "incomplete_body": "设备回传的数据不完整。",
    "verification_unavailable": "登记服务暂时无法校验设备信息。",
    "device_conflict": "这个登记请求已被另一台设备使用。",
}


class RegistrationError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


def device_identifier(body, challenge, ca_file):
    command = ["openssl", "cms", "-verify", "-inform", "DER", "-binary"]
    command += ["-CAfile", ca_file, "-purpose", "any"] if ca_file else ["-noverify"]
    try:
        result = subprocess.run(command, input=body, capture_output=True, timeout=4)
    except (OSError, subprocess.TimeoutExpired):
        raise RegistrationError("verification_unavailable") from None
    if result.returncode != 0:
        raise RegistrationError("invalid_signature")
    try:
        value = plistlib.loads(result.stdout)
    except (plistlib.InvalidFileException, ExpatError, ValueError, TypeError, IndexError, AttributeError):
        raise RegistrationError("invalid_plist") from None
    if not isinstance(value, dict):
        raise RegistrationError("invalid_plist")
    returned = value.get("CHALLENGE", value.get("Challenge"))
    if isinstance(returned, str):
        returned = returned.encode("utf-8")
    if not isinstance(returned, bytes) or not secrets.compare_digest(challenge.encode(), returned):
        raise RegistrationError("invalid_challenge")
    udid = value.get("UDID")
    if not isinstance(udid, str) or not UDID.fullmatch(udid):
        raise RegistrationError("invalid_udid")
    return udid.upper()

class Enrollment:
    def __init__(self, expires, download_key):
        self.callback_id = secrets.token_urlsafe(32)
        self.challenge = secrets.token_urlsafe(32)
        self.download_key = download_key
        self.expires = expires
        self.receipt = None
        self.udid = None
        self.error = None


class Registry:
    def __init__(self, public):
        self.public = public
        self.landing = PREFIX + "/" + ("" if public else secrets.token_urlsafe(32))
        self.download = self.landing.rstrip("/") + "/profile.mobileconfig"
        self.invite_expires = time.monotonic() + 900
        self.used = False
        self.sessions = {}
        self.link_secret = secrets.token_bytes(32)

    def download_key(self, browser_key):
        return hmac.new(self.link_secret, browser_key.encode("ascii"), hashlib.sha256).hexdigest()

    def expire(self):
        now = time.monotonic()
        self.sessions = {key: item for key, item in self.sessions.items()
                         if item.expires > now}

    def accepting(self):
        return self.public or (not self.used and time.monotonic() < self.invite_expires)

    def start(self, key):
        deadline = time.monotonic() + 900 if self.public else self.invite_expires
        enrollment = Enrollment(deadline, key)
        self.sessions[enrollment.callback_id] = enrollment
        return enrollment

    def finish(self, item, udid):
        if not self.public:
            self.used = True
            self.sessions = {item.callback_id: item}
        item.udid = udid
        item.receipt = secrets.token_urlsafe(32)
        item.error = None
        item.expires = time.monotonic() + 600


class RegistrationServer(HTTPServer):
    def service_actions(self):
        self.registry.expire()

    def handle_error(self, request, client_address):
        # Do not log an enrollment URL, receipt or device identifier.
        pass


def handler(origin, registry, ca_file):
    class Page(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def setup(self):
            super().setup()
            self.connection.settimeout(8)

        def respond(self, status, body=b"", kind="text/plain; charset=utf-8", **headers):
            self.send_response(status)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Content-Security-Policy", f"default-src 'none'; style-src 'sha256-{STYLE_DIGEST}'; frame-ancestors 'none'; base-uri 'none'")
            for key, value in headers.items():
                self.send_header(key.replace("_", "-"), value)
            self.end_headers()
            if self.command != "HEAD":
                self.wfile.write(body)

        def page(self, title, content, **headers):
            document = f"""<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{title}</title><style>{STYLE}</style></head><body>
<main><h1>{title}</h1>{content}</main></body></html>"""
            self.respond(200, document.encode(), "text/html; charset=utf-8", **headers)

        def callback(self, path):
            prefix = PREFIX + "/callback/"
            if not path.startswith(prefix):
                return None
            return registry.sessions.get(path[len(prefix):].rstrip("/"))

        def show_result(self, result):
            self.page("这台 iPhone 的 UDID", f"<p><code>{html.escape(result.udid)}</code></p>"
                      "<p>长按上方的完整标识，轻点「拷贝」，私发给为你准备秘箱安装包的人。结果页可查看 10 分钟。</p>"
                      "<p>对方登记好这台设备后，会另发秘箱的安装链接。</p>")

        def result_for_path(self, path):
            prefix = PREFIX + "/result/"
            if not path.startswith(prefix):
                return None
            token = path[len(prefix):]
            return next((item for item in registry.sessions.values() if item.receipt == token), None)

        def do_HEAD(self):
            self.do_GET()

        def do_GET(self):
            registry.expire()
            url = urlsplit(self.path)
            path = url.path
            if path.startswith(PREFIX + "/callback/"):
                self.respond(200 if self.callback(path) else 410)
                return
            try:
                cookie = SimpleCookie(self.headers.get("Cookie", "")).get("mixiang_enrollment")
            except CookieError:
                cookie = None
            browser_key = cookie.value if cookie and re.fullmatch(r"[A-Za-z0-9_-]{43}", cookie.value) else secrets.token_urlsafe(32)
            key = registry.download_key(browser_key)
            browser_cookie = f"mixiang_enrollment={browser_key}; Path={PREFIX}/; Max-Age=1500; Secure; HttpOnly; SameSite=Lax"
            browser = next((item for item in registry.sessions.values() if item.download_key == key), None)
            result = self.result_for_path(path)
            if path == registry.landing and browser and browser.receipt:
                result = browser
            if result:
                self.show_result(result)
            elif path == registry.landing and registry.accepting():
                status = ""
                if browser:
                    if browser.error:
                        status = f'<p role="alert"><strong>{ERROR_MESSAGES[browser.error]}</strong> 请重新下载描述文件后再安装。</p>'
                    else:
                        status = "<p><strong>正在等待这台 iPhone 回传 UDID。</strong> 请在设置中确认安装，然后回到此页刷新。</p>"
                self.page("秘箱设备登记", """
{status}
<p>请在要安装秘箱的 iPhone 上用 Safari 打开此页。登记需要这台手机的设备标识（UDID），用于给它准备安装包。</p>
<ol>
  <li><strong>下载描述文件</strong>
    <p>点下方按钮，然后在系统提示中轻点「允许」。确认安装后，手机会将 UDID 发送给秘箱登记服务。</p>
    <a class="download" href="{profile_url}">下载登记描述文件</a></li>
  <li><strong>在「设置」中安装</strong>
    <p>回到 iPhone 主屏幕，打开「设置」，轻点「已下载描述文件」。核对名称是「秘箱设备登记」，请求的信息只有设备标识 UDID。此描述文件未签名。确认后，轻点右上角的「安装」，按系统提示输入锁屏密码。</p></li>
  <li><strong>回到 Safari 复制 UDID</strong>
    <p>确认安装后，在 Safari 查看结果。如果仍停留在设置里或看到系统提示，先回到刚才的 Safari 标签页刷新，查看登记进度。长按完整的 UDID，轻点「拷贝」，私发给准备安装包的人。结果保留 10 分钟。</p></li>
</ol>
<p>iPhone 会在下载 8 分钟后清理待安装的描述文件。如果没有看到「已下载描述文件」，可回到本页重新下载。<a href="https://support.apple.com/zh-cn/102400">Apple 安装说明</a></p>
<p>完成登记后，你会另行收到秘箱 App 的安装链接。</p>
""".format(status=status, profile_url=registry.download + "?session=" + key), Set_Cookie=browser_cookie)
            elif path == registry.landing and registry.used:
                self.page("设备登记已结束", "<p>若你刚刚完成登记，请在原来的 Safari 标签页查看结果。</p>")
            elif path == registry.download and registry.accepting():
                # The system downloader may fetch the Safari link without Safari cookies.
                query = parse_qs(url.query, keep_blank_values=True)
                link_keys = query.get("session", [key])
                if len(link_keys) != 1 or not re.fullmatch(r"[0-9a-f]{64}", link_keys[0]):
                    self.respond(400)
                    return
                download_key = link_keys[0]
                item = next((entry for entry in registry.sessions.values()
                             if entry.download_key == download_key), None)
                if not item and len(registry.sessions) >= 128:
                    self.respond(429, "登记请求较多，请稍后重试。".encode(), Retry_After="60")
                    return
                item = item or registry.start(download_key)
                if registry.public and not item.receipt:
                    item.expires = time.monotonic() + 900
                callback_url = origin + PREFIX + "/callback/" + item.callback_id
                headers = {"Content_Disposition": 'attachment; filename="mixiang-registration.mobileconfig"'}
                if "session" not in query:
                    headers["Set_Cookie"] = browser_cookie
                if self.command == "GET":
                    item.error = None
                    print("registration stage=downloaded", flush=True)
                self.respond(200, profile(callback_url, item.challenge),
                             "application/x-apple-aspen-config", **headers)
            else:
                self.respond(404, b"Registration link unavailable")

        def do_POST(self):
            registry.expire()
            path = urlsplit(self.path).path
            # Some clients preserve POST when following the redirect. A receipt is
            # read-only and never processes the posted device data a second time.
            result = self.result_for_path(path)
            if result:
                self.show_result(result)
                return
            item = self.callback(path)
            if item is None:
                if path.startswith(PREFIX + "/callback/"):
                    print("registration stage=rejected reason=session_unavailable", flush=True)
                    self.respond(410)
                else:
                    self.respond(404)
                return
            try:
                raw_length = self.headers.get("Content-Length", "")
                if not re.fullmatch(r"[0-9]{1,6}", raw_length) or not 0 < int(raw_length) <= LIMIT:
                    raise RegistrationError("invalid_length")
                length = int(raw_length)
                body = self.rfile.read(length)
                if len(body) != length:
                    raise RegistrationError("incomplete_body")
                udid = device_identifier(body, item.challenge, ca_file)
                if item.udid is not None and item.udid != udid:
                    raise RegistrationError("device_conflict")
            except (RegistrationError, OSError) as error:
                code = error.code if isinstance(error, RegistrationError) else "incomplete_body"
                if not item.receipt:
                    item.error = code
                print(f"registration stage=rejected reason={code}", flush=True)
                status = {"invalid_length": 413, "device_conflict": 409, "verification_unavailable": 503}.get(code, 400)
                self.respond(status)
                return
            if item.udid is None:
                registry.finish(item, udid)
            print("registration stage=accepted", flush=True)
            self.respond(301, Location=origin + PREFIX + "/result/" + item.receipt)

    return Page

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True, help="HTTPS origin served by a reverse proxy")
    parser.add_argument("--port", type=int, default=8094)
    parser.add_argument("--device-ca", help="Optional PEM trust bundle for device CMS signatures")
    parser.add_argument("--public-guide", action="store_true",
                        help="Serve a stable guide with separate short-lived enrollments for each browser")
    args = parser.parse_args()
    url = urlsplit(args.origin)
    if (url.scheme != "https" or not url.hostname or url.username or url.password
            or url.path not in ("", "/") or url.query or url.fragment):
        parser.error("--origin must be a bare HTTPS origin")
    origin = args.origin.rstrip("/")
    registry = Registry(args.public_guide)
    with RegistrationServer(("127.0.0.1", args.port), handler(origin, registry, args.device_ca)) as server:
        server.registry = registry
        print(origin + registry.landing, flush=True)
        server.serve_forever()

if __name__ == "__main__":
    main()
