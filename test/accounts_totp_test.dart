import 'package:flutter_test/flutter_test.dart';
import 'package:keyfolio/accounts/totp.dart';

void main() {
  test('RFC 6238 Appendix B verification vectors', () {
    // Base32 encodings of the 20, 32 and 64 byte RFC reference secrets.
    const secrets = {
      'SHA1': 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ',
      'SHA256': 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA',
      'SHA512':
          'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNA',
    };
    const vectors = {
      59: ['94287082', '46119246', '90693936'],
      1111111109: ['07081804', '68084774', '25091201'],
      1111111111: ['14050471', '67062674', '99943326'],
      1234567890: ['89005924', '91819424', '93441116'],
      2000000000: ['69279037', '90698825', '38618901'],
      20000000000: ['65353130', '77737706', '47863826'],
    };
    for (final entry in vectors.entries) {
      final now = DateTime.fromMillisecondsSinceEpoch(
        entry.key * 1000,
        isUtc: true,
      );
      final codes = secrets.entries.map((algorithm) {
        final config = TotpCredential.parse(
          'otpauth://totp/test?secret=${algorithm.value}&algorithm=${algorithm.key}&digits=8',
        );
        return config.codeAt(now);
      }).toList();
      expect(codes, entry.value);
    }
  });

  test('supports manual input and round-trips custom periods and labels', () {
    final manual = TotpCredential.parse(
      'jbsw y3dp ehpk-3pxp',
      label: '个人 / 邮箱',
    );
    expect(TotpCredential.parse(manual.uri).label, manual.label);
    expect(manual.digits, 6);
    final imported = TotpCredential.parse(
      'otpauth://totp/Acme%3Aname?secret=JBSWY3DPEHPK3PXP&issuer=Acme&period=60',
    );
    final before = DateTime.fromMillisecondsSinceEpoch(59000, isUtc: true);
    expect(imported.remainingAt(before), 1);
    expect(imported.remainingAt(before.add(const Duration(seconds: 1))), 60);
    expect(TotpCredential.parse(imported.uri).period, 60);
  });

  test(
    'rejects unsupported OTP types, invalid Base32, and unsupported settings',
    () {
      for (final source in [
        'otpauth://hotp/service?secret=JBSWY3DPEHPK3PXP',
        'https://example.com/bind',
        '⚡',
        'A',
        'A7',
        'AA======AAAA',
        'otpauth://totp/service?secret=JBSWY3DPEHPK3PXP&period=0',
        'otpauth://totp/service?secret=JBSWY3DPEHPK3PXP&digits=10',
      ]) {
        expect(() => TotpCredential.parse(source), throwsFormatException);
      }
    },
  );
}
