package org.example.mixiang;

import android.content.Intent;
import android.os.Bundle;
import android.view.WindowManager;
import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.io.IOException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class MainActivity extends FlutterActivity {
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private final BackupDocuments backups = new BackupDocuments(this, io);

    @Override
    protected void onCreate(Bundle state) {
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        super.onCreate(state);
    }

    @Override
    public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        var messenger = engine.getDartExecutor().getBinaryMessenger();
        new MethodChannel(messenger, "vault/android").setMethodCallHandler(this::service);
        new MethodChannel(messenger, "vault/accounts").setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "copy":
                    SecureClipboard.copy(this, call.arguments(), result);
                    break;
                case "reconcile":
                case "permission":
                    result.success("unavailable");
                    break;
                default:
                    result.notImplemented();
            }
        });
    }

    private void service(MethodCall call, MethodChannel.Result result) {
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
        if (!backups.complete(code, status, data)) super.onActivityResult(code, status, data);
    }

    @Override
    protected void onDestroy() {
        io.shutdown();
        super.onDestroy();
    }
}
