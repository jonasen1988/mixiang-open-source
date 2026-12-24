import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

bool get isWindowsDesktop => defaultTargetPlatform == TargetPlatform.windows;
bool get isAndroidDevice => Platform.isAndroid;
bool get supportsMobileServices =>
    isAndroidDevice || defaultTargetPlatform == TargetPlatform.iOS;
bool get usesLocalBackup => isWindowsDesktop || isAndroidDevice;
