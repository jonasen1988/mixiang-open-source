import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const vaultAppName = '秘箱';
const ink = Color(0xff1a3028);
const leaf = Color(0xff176b55);
const slate = Color(0xff53695f);
const canvas = Color(0xfff7f8f5);
const line = Color(0xffdbe3dc);

ThemeData vaultTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: leaf).copyWith(
    primary: leaf,
    onPrimary: Colors.white,
    surface: canvas,
    onSurface: ink,
    outlineVariant: line,
  );
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: canvas,
    appBarTheme: const AppBarTheme(
      backgroundColor: canvas,
      foregroundColor: ink,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: line),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 46),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
  );
}

class VaultMark extends StatelessWidget {
  const VaultMark({super.key, this.size = 44});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: leaf,
      borderRadius: BorderRadius.circular(size * .28),
    ),
    child: Icon(
      Icons.key_rounded,
      color: const Color(0xffddf5de),
      size: size * .67,
    ),
  );
}

String displayError(Object error) {
  if (error is PlatformException) {
    return error.message ?? '系统服务暂时不可用，请稍后重试。';
  }
  return error.toString().replaceFirst(
    RegExp(r'^(Bad state: |Exception: |FormatException: )'),
    '',
  );
}

String shortDate(DateTime date, {bool includeTime = false}) {
  final d = date.toLocal();
  final day = '${d.year}年${d.month}月${d.day}日';
  String padded(int n) => n.toString().padLeft(2, '0');
  return includeTime ? '$day ${padded(d.hour)}:${padded(d.minute)}' : day;
}
