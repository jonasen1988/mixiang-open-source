package org.example.mixiang;

import android.app.Activity;
import android.content.ContentResolver;
import android.content.Intent;
import android.net.Uri;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.Date;
import java.util.Locale;
import java.util.concurrent.ExecutorService;

/** User-picked, encrypted snapshots only. No broad storage permission. */
final class BackupDocuments {
    private static final int PICK = 0x4D01;
    private static final int SAVE = 0x4D02;
    private static final int LIMIT = 32 * 1024 * 1024;
    private final Activity activity;
    private final ExecutorService io;
    private MethodChannel.Result pending;
    private String payload;

    BackupDocuments(Activity activity, ExecutorService io) {
        this.activity = activity;
        this.io = io;
    }

    void choose(MethodCall call, MethodChannel.Result result) {
        if (pending != null) {
            result.error("busy", "已有文件选择器打开。", null);
            return;
        }
        boolean save = call.method.equals("backupExport");
        String contents = save ? call.argument("payload") : null;
        if (save && (contents == null || contents.isEmpty() || contents.length() > LIMIT)) {
            result.error("invalid_backup", "备份为空或超过 32 MB。", null);
            return;
        }
        Intent intent = new Intent(save ? Intent.ACTION_CREATE_DOCUMENT : Intent.ACTION_OPEN_DOCUMENT);
        intent.addCategory(Intent.CATEGORY_OPENABLE);
        intent.setType(save ? "application/octet-stream" : "*/*");
        if (save) {
            String stamp = new SimpleDateFormat("yyyyMMdd-HHmmss", Locale.ROOT).format(new Date());
            intent.putExtra(Intent.EXTRA_TITLE, "秘箱-" + stamp + ".vbackup");
        }
        pending = result;
        payload = contents;
        try {
            activity.startActivityForResult(intent, save ? SAVE : PICK);
        } catch (RuntimeException ex) {
            pending = null;
            payload = null;
            result.error("file_picker", "无法打开系统文件选择器。", null);
        }
    }

    boolean complete(int request, int status, Intent data) {
        if (request != PICK && request != SAVE) return false;
        if (pending == null) return true;
        MethodChannel.Result result = pending;
        String contents = payload;
        pending = null;
        payload = null;
        boolean save = request == SAVE;
        if (status != Activity.RESULT_OK) {
            result.success(save ? Boolean.FALSE : null);
            return true;
        }
        Uri uri = data == null ? null : data.getData();
        if (uri == null || !ContentResolver.SCHEME_CONTENT.equals(uri.getScheme())) {
            result.error("invalid_path", "请选择有效的备份位置。", null);
            return true;
        }
        ContentResolver resolver = activity.getContentResolver();
        io.execute(() -> {
            try {
                if (save) {
                    byte[] bytes = contents.getBytes(StandardCharsets.UTF_8);
                    if (bytes.length > LIMIT) throw new IOException();
                    try (OutputStream out = resolver.openOutputStream(uri, "wt")) {
                        if (out == null) throw new IOException();
                        out.write(bytes);
                        out.flush();
                    }
                    result.success(true);
                } else {
                    result.success(read(resolver, uri));
                }
            } catch (IOException | RuntimeException ex) {
                result.error("backup_file", save ? "无法写入加密备份。"
                        : "请选择不超过 32 MB 的有效 .vbackup 加密备份。", null);
            }
        });
        return true;
    }

    private static String read(ContentResolver resolver, Uri uri) throws IOException {
        try (InputStream in = resolver.openInputStream(uri)) {
            if (in == null) throw new IOException();
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            byte[] block = new byte[16384];
            int n;
            while ((n = in.read(block)) != -1) {
                if (output.size() > LIMIT - n) throw new IOException();
                output.write(block, 0, n);
            }
            if (output.size() == 0) throw new IOException();
            ByteBuffer data = ByteBuffer.wrap(output.toByteArray());
            return StandardCharsets.UTF_8.newDecoder().decode(data).toString();
        }
    }
}
