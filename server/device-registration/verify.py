#!/usr/bin/env python3
"""Exercise an explicitly specified device-registration origin with synthetic device data."""
import argparse
import http.client
import plistlib
import re
import secrets
import subprocess
import tempfile
import time
from html.parser import HTMLParser
from http.cookies import SimpleCookie
from pathlib import Path
from urllib.parse import urljoin, urlsplit

LANDING = "/device-registration/"
PROFILE_TYPE = "application/x-apple-aspen-config"

class DownloadLink(HTMLParser):
    def __init__(self):
        super().__init__()
        self.href = None

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        href = attrs.get("href", "")
        if tag == "a" and (".mobileconfig" in href or "download" in attrs.get("class", "").split()):
            self.href = href

class Client:
    def __init__(self, origin):
        self.origin = urlsplit(origin)
        if self.origin.scheme not in ("http", "https") or not self.origin.hostname:
            raise ValueError("Pass a fully qualified HTTP(S) origin")
        if self.origin.scheme == "http" and self.origin.hostname not in ("127.0.0.1", "localhost", "::1"):
            raise ValueError("Only use HTTP on a local test server")
        self.connection = http.client.HTTPSConnection if self.origin.scheme == "https" else http.client.HTTPConnection

    def request(self, method, path, *, cookie=None, body=None):
        conn = self.connection(self.origin.hostname, port=self.origin.port, timeout=12)
        headers = {}
        if cookie:
            headers["Cookie"] = cookie
        if body is not None:
            headers["Content-Type"] = "application/pkcs7-signature"
        try:
            conn.request(method, path, body=body, headers=headers)
            r = conn.getresponse()
            return r.status, dict((k.lower(),v) for k,v in r.getheaders()), r.read()
        finally:
            conn.close()
            if self.origin.scheme == "https":
                time.sleep(0.4)

    def path(self, absolute):
        parsed = urlsplit(absolute)
        assert parsed.scheme == "https" or self.origin.scheme == "http"
        if self.origin.scheme == "https":
            assert parsed.netloc == self.origin.netloc
        assert parsed.path.startswith(LANDING)
        return parsed.path + ("?" + parsed.query if parsed.query else "")

    def landing(self, cookie=None):
        status, headers, body = self.request("GET", LANDING, cookie=cookie)
        assert status == 200, ("landing", status)
        assert "no-store" in headers.get("cache-control", "").lower()
        return headers, body

    def new_device(self):
        headers, page = self.landing()
        cookie = SimpleCookie()
        cookie.load(headers.get("set-cookie", ""))
        assert len(cookie) == 1, "First visit must set a Safari enrollment cookie"
        key, morsel = next(iter(cookie.items()))
        assert morsel["secure"] and morsel["httponly"]
        browser = key + "=" + morsel.value
        parser = DownloadLink()
        parser.feed(page.decode())
        assert parser.href, "Missing profile link in guide"
        download_url = urljoin(self.origin.geturl().rstrip("/") + LANDING, parser.href)
        status, headers, profile = self.request("GET", self.path(download_url))
        assert status == 200, ("profile", status)
        assert "set-cookie" not in headers, "System download replaced Safari session"
        assert headers["content-type"].split(";")[0].lower() == PROFILE_TYPE
        payload = plistlib.loads(profile)
        assert payload["PayloadType"] == "Profile Service"
        content = payload["PayloadContent"]
        assert content["DeviceAttributes"] == ["UDID"]
        return browser, content["URL"], content["Challenge"]

def verify(origin):
    client = Client(origin)
    first, callback_url, challenge = client.new_device()
    second, other_url, other_challenge = client.new_device()
    callback = client.path(callback_url)
    other_callback = client.path(other_url)
    assert first != second and callback != other_callback and challenge != other_challenge
    device = secrets.token_hex(4).upper() + "-" + secrets.token_hex(8).upper()
    other_device = secrets.token_hex(20).upper()
    with tempfile.TemporaryDirectory() as directory:
        key = str(Path(directory) / "private.pem")
        cert = str(Path(directory) / "cert.pem")
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1",
                        "-subj", "/CN=Synthetic enrollment regression", "-keyout", key, "-out", cert],
                       capture_output=True, check=True)

        def sign(device_id, token, *, direct_signature=False):
            options = ["-noattr", "-md", "sha1"] if direct_signature else ["-md", "sha256"]
            return subprocess.run(["openssl", "cms", "-sign", "-binary", "-nodetach", "-outform", "DER",
                                   "-signer", cert, "-inkey", key, *options],
                                  input=plistlib.dumps({"CHALLENGE": token, "UDID": device_id}),
                                  capture_output=True, check=True).stdout

        probe, _, probe_body = client.request("HEAD", callback)
        assert probe == 200 and not probe_body
        status, _, _ = client.request("POST", callback, body=b"not-signed-cms")
        assert status == 400, ("invalid CMS", status)
        for cookie, visible in ((first, True), (second, False), (None, False)):
            _, page = client.landing(cookie)
            assert (b'role="alert"' in page) == visible, "Failure notice visible to wrong browser"
        receipt = None
        for attempt in range(2):
            token = challenge.encode("ascii") if attempt else challenge
            body = sign(device, token, direct_signature=not attempt)
            status, headers, body = client.request("POST", callback + "?source=settings", body=body)
            assert status == 301, ("Settings submission", attempt + 1, status)
            assert not body and "no-store" in headers.get("cache-control", "").lower()
            location = headers["location"]
            result_url = urlsplit(location)
            callback_origin = urlsplit(callback_url)
            assert (result_url.scheme, result_url.netloc) == (callback_origin.scheme, callback_origin.netloc)
            assert re.fullmatch(LANDING + r"result/[A-Za-z0-9_-]{32,}", result_url.path)
            assert not result_url.fragment and not result_url.query
            assert all(secret not in location for secret in (device, challenge, first.split("=", 1)[1]))
            if receipt is None:
                receipt = location
            else:
                assert location == receipt, "Retry issued a different receipt"
            status, _, result = client.request("GET", client.path(location))
            assert status == 200 and device.encode() in result
        # Some system clients preserve POST when following the handoff.
        status, _, result = client.request("POST", client.path(receipt), body=b"")
        assert status == 200 and device.encode() in result
        status, _, _ = client.request("POST", callback, body=sign(other_device, challenge))
        assert status in (400, 409), ("conflicting device", status)
        status, _, _ = client.request("POST", callback, body=sign(device, other_challenge))
        assert status == 400, ("mismatched challenge", status)
        for cookie, visible in ((second, False), (None, False), (first, True)):
            _, page = client.landing(cookie)
            assert (device.encode() in page) == visible, "Incorrect device on landing page"
            assert other_device.encode() not in page, "Conflict overwrote identifier"
        status, _, _ = client.request("POST", other_callback, body=sign(other_device, other_challenge))
        assert status == 301, ("second device", status)
        _, second_result = client.landing(second)
        assert other_device.encode() in second_result and device.encode() not in second_result
    print("Verified Safari handoff, CMS with and without signed attributes, private error notices, stable redirects on retry, and isolated results.")

if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--origin", required=True)
    verify(parser.parse_args().origin)
