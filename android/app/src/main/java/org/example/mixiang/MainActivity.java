package org.example.mixiang;

import android.content.Intent;
import android.os.Bundle;
import android.os.Build;
import android.net.Uri;
import android.provider.Settings;
import org.json.JSONObject;
import java.util.Map;
import android.view.WindowManager;
import io.flutter.embedding.android.FlutterFragmentActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.io.IOException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class MainActivity extends FlutterFragmentActivity {
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final AndroidVoice voice = new AndroidVoice(this);
    private final QRScanner qr = new QRScanner(this);
    private final ExpiryAlarms alarms = new ExpiryAlarms();
    private AppPrivacy privacy;
    private BiometricKey biometrics;
    private MethodChannel widgetLink;
    private boolean openExpiry;
    private final BackupDocuments backups = new BackupDocuments(this, io);

    @Override
    protected void onCreate(Bundle state) {
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        openExpiry = state == null && ExpiryAlarms.opensList(getIntent());
        super.onCreate(state);
    }

    @Override
    public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        var messenger = engine.getDartExecutor().getBinaryMessenger();
        voice.register(messenger);
        privacy = new AppPrivacy(this, io);
        biometrics = new BiometricKey(this);
        new MethodChannel(messenger, "vault/app-privacy").setMethodCallHandler(privacy);
        new MethodChannel(messenger, "vault/autofill").setMethodCallHandler(this::autofill);
        new MethodChannel(messenger, "vault/expiry-widget").setMethodCallHandler((call, result) -> {
            if (!call.method.equals("publish") && !call.method.equals("clear")) { result.notImplemented(); return; }
            io.execute(() -> {
                try {
                    ExpiryWidget.publish(this, call.method.equals("clear") ? null : new JSONObject((Map<?,?>)call.arguments));
                    result.success(null);
                } catch (Exception ex) {
                    result.error("widget", "暂时无法更新到期小组件。", null);
                }
            });
        });
        widgetLink = new MethodChannel(messenger, "vault/expiry-widget-link");
        widgetLink.setMethodCallHandler((call, result) -> {
            if (!"takeRequest".equals(call.method)) { result.notImplemented(); return; }
            boolean pending = openExpiry;
            openExpiry = false;
            result.success(pending);
        });
        new MethodChannel(messenger, "vault/android").setMethodCallHandler(this::service);
        new MethodChannel(messenger, "vault/accounts").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "copy":
                    SecureClipboard.copy(this, call.arguments(), result);
                    break;
                case "readQr":
                    qr.read(call.arguments(), result);
                    break;
                case "reconcile":
                case "permission":
                    alarms.handle(this, call, result);
                    break;
                default:
                    result.notImplemented();
            }
        });
    }

    private void autofill(MethodCall call, MethodChannel.Result result) {
        if ("supported".equals(call.method)) {
            result.success(Build.VERSION.SDK_INT >= 26 &&
                    getPackageManager().hasSystemFeature("android.software.autofill"));
            return;
        }
        if ("openSettings".equals(call.method)) {
            try {
                if (Build.VERSION.SDK_INT < 26) { result.success(false); return; }
                startActivity(new Intent(Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE,
                        Uri.parse("package:" + getPackageName())));
                result.success(true);
            } catch (RuntimeException ignored) { result.success(false); }
            return;
        }
        io.execute(() -> {
            try {
                AutofillStore store = new AutofillStore(this);
                if ("clear".equals(call.method)) store.clear();
                else if ("publish".equals(call.method)) {
                    if (Build.VERSION.SDK_INT >= 26 && getPackageManager().hasSystemFeature("android.software.autofill")) {
                        store.save(call.argument("snapshot"));
                    } else store.clear();
                }
                else { result.notImplemented(); return; }
                result.success(null);
            } catch (Exception ex) { result.error("autofill", "无法更新自动填充。", null); }
        });
    }

    private void service(MethodCall call, MethodChannel.Result result) {
        if ("biometricAvailable".equals(call.method)) { result.success(biometrics.available()); return; }
        if ("biometricSave".equals(call.method) || "biometricRead".equals(call.method)) {
            String secret = "biometricSave".equals(call.method) ? call.argument("secret") : null;
            biometrics.authenticate(secret, (value, ok) -> {
                if (ok) result.success(value);
                else result.error("biometric_failed", "生物识别未通过，请重试或使用主密码。", null);
            });
            return;
        }
        if ("biometricClear".equals(call.method)) {
            try { biometrics.clear(); result.success(null); }
            catch (Exception ex) { result.error("biometric_clear", "无法移除生物识别密钥。", null); }
            return;
        }
        if ("backupExport".equals(call.method) || "backupPick".equals(call.method)) {
            backups.choose(call, result);
            return;
        }
        io.execute(() -> {
            try {
                File directory = getNoBackupFilesDir();
                switch (call.method) {
                    case "dataDirectory":
                        result.success(directory.getAbsolutePath());
                        break;
                    case "navigationDirectory":
                        File navigation = new File(directory, "DeviceNavigation");
                        if (!navigation.isDirectory() && !navigation.mkdirs()) throw new IOException();
                        result.success(navigation.getAbsolutePath());
                        break;
                    case "passwordlessSave":
                        PasswordlessKey.save(directory, call.argument("key"));
                        result.success(null);
                        break;
                    case "passwordlessRead":
                        result.success(PasswordlessKey.read(directory));
                        break;
                    case "passwordlessClear":
                        PasswordlessKey.clear(directory);
                        result.success(null);
                        break;
                    default:
                        result.notImplemented();
                }
            } catch (Exception ex) {
                // Never forward credentials, paths or system error details to Dart.
                result.error("android_storage", "无法访问本机存储或免密解锁密钥，请使用主密码。", null);
            }
        });
    }

    @Override
    public void onWindowFocusChanged(boolean focused) {
        super.onWindowFocusChanged(focused);
        if (focused) SecureClipboard.expire(this);
    }

    @Override
    protected void onActivityResult(int code, int status, Intent data) {
        if (qr.complete(code, status, data)) return;
        if (!backups.complete(code, status, data)) super.onActivityResult(code, status, data);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (ExpiryAlarms.opensList(intent)) {
            openExpiry = true;
            if (widgetLink != null) widgetLink.invokeMethod("openRequested", null);
        }
    }

    @Override public void onRequestPermissionsResult(int code, String[] permissions, int[] results) {
        if (voice.permission(code) || qr.permission(code) || alarms.permissionResult(this, code)) return;
        super.onRequestPermissionsResult(code, permissions, results);
    }

    @Override protected void onStop() {
        if (privacy != null) privacy.background();
        if (biometrics != null) biometrics.cancel();
        voice.background();
        qr.background();
        super.onStop();
    }

    @Override protected void onDestroy() {
        if (privacy != null) privacy.background();
        if (biometrics != null) biometrics.cancel();
        voice.dispose();
        qr.dispose();
        io.shutdown();
        super.onDestroy();
    }
}
