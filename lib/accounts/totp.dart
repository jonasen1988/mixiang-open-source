import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Configuration for an offline time-based one-time password (RFC 6238).
class TotpCredential {
  TotpCredential._(
    this._key,
    this.secret,
    this.algorithm,
    this.digits,
    this.period,
    this.label,
    this.issuer,
  );

  final Uint8List _key;
  final String secret;
  final String algorithm;
  final int digits;
  final int period;
  final String label;
  final String? issuer;

  factory TotpCredential.parse(String input, {String label = '账户'}) {
    var secret = input.trim();
    var algorithm = 'SHA1';
    var digits = 6;
    var period = 30;
    String? issuer;
    if (secret.contains(':')) {
      final uri = Uri.tryParse(secret);
      if (uri == null || uri.scheme != 'otpauth' || uri.host != 'totp') {
        throw const FormatException('仅支持 TOTP 绑定链接或 Base32 设置密钥');
      }
      final parameters = uri.queryParameters;
      secret = parameters['secret'] ?? '';
      algorithm = (parameters['algorithm'] ?? 'SHA1').toUpperCase();
      digits = int.tryParse(parameters['digits'] ?? '6') ?? 0;
      period = int.tryParse(parameters['period'] ?? '30') ?? 0;
      if (uri.pathSegments.isNotEmpty && uri.pathSegments.first.isNotEmpty) {
        label = uri.pathSegments.join('/');
      }
      issuer = parameters['issuer'];
    }
    if (!const {'SHA1', 'SHA256', 'SHA512'}.contains(algorithm)) {
      throw const FormatException('不支持此验证码算法');
    }
    if (digits != 6 && digits != 8) {
      throw const FormatException('验证码位数须为 6 或 8');
    }
    if (period < 1 || period > 86400) {
      throw const FormatException('验证码周期无效');
    }
    final normalized = secret.replaceAll(RegExp(r'[\s-]'), '').toUpperCase();
    if (!RegExp(r'^[A-Z2-7]+=*$').hasMatch(normalized)) {
      throw const FormatException('请输入有效的 Base32 设置密钥');
    }
    final raw = normalized.replaceAll('=', '');
    final remainder = raw.length % 8;
    if (!const {0, 2, 4, 5, 7}.contains(remainder) ||
        (normalized != raw &&
            normalized.length != ((raw.length + 7) ~/ 8) * 8)) {
      throw const FormatException('设置密钥的长度无效');
    }
    const alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';
    final bytes = <int>[];
    var buffer = 0;
    var bits = 0;
    for (final character in raw.split('')) {
      buffer = (buffer << 5) | alphabet.indexOf(character);
      bits += 5;
      if (bits >= 8) {
        bits -= 8;
        bytes.add(buffer >> bits);
        buffer &= (1 << bits) - 1;
      }
    }
    if (buffer != 0 || bytes.isEmpty) {
      throw const FormatException('设置密钥编码不完整');
    }
    return TotpCredential._(
      Uint8List.fromList(bytes),
      raw,
      algorithm,
      digits,
      period,
      label,
      issuer,
    );
  }

  String get uri => Uri(
    scheme: 'otpauth',
    host: 'totp',
    pathSegments: [label],
    queryParameters: {
      'secret': secret,
      if (issuer != null && issuer!.isNotEmpty) 'issuer': issuer,
      'algorithm': algorithm,
      'digits': digits.toString(),
      'period': period.toString(),
    },
  ).toString();

  String codeAt(DateTime time) {
    final seconds = time.millisecondsSinceEpoch ~/ 1000;
    final counter = ByteData(8)..setUint64(0, seconds ~/ period);
    final hash = switch (algorithm) {
      'SHA256' => sha256,
      'SHA512' => sha512,
      _ => sha1,
    };
    final digest = Hmac(hash, _key).convert(counter.buffer.asUint8List()).bytes;
    final offset = digest.last & 15;
    final truncated =
        ((digest[offset] & 127) << 24) |
        (digest[offset + 1] << 16) |
        (digest[offset + 2] << 8) |
        digest[offset + 3];
    final modulus = digits == 8 ? 100000000 : 1000000;
    return (truncated % modulus).toString().padLeft(digits, '0');
  }

  int remainingAt(DateTime time) =>
      period - (time.millisecondsSinceEpoch ~/ 1000) % period;
}
