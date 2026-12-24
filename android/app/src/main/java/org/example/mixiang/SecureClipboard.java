package org.example.mixiang;

import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager;
import android.content.Context;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.PersistableBundle;
import android.os.SystemClock;
import io.flutter.plugin.common.MethodChannel;
import java.util.UUID;

final class SecureClipboard {
    private static final String OWNER = "mixiang.clip.v1";
    private static final long LIFETIME_MS = 60_000;
    private static String marker;
    private static long deadline;

    static void copy(Context context, Object value, MethodChannel.Result result) {
        if (!(value instanceof String) || ((String) value).isEmpty()) {
            result.error("invalid_copy", "无法复制空内容。", null);
            return;
        }
        Context app = context.getApplicationContext();
        try {
            ClipData clip = ClipData.newPlainText("秘箱", (String) value);
            String id = UUID.randomUUID().toString();
            PersistableBundle flags = new PersistableBundle();
            flags.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true);
            flags.putString(OWNER, id);
            clip.getDescription().setExtras(flags);
            app.getSystemService(ClipboardManager.class).setPrimaryClip(clip);
            marker = id;
            deadline = SystemClock.elapsedRealtime() + LIFETIME_MS;
            new Handler(Looper.getMainLooper()).postDelayed(() -> expire(app), LIFETIME_MS);
            result.success(null);
        } catch (RuntimeException ex) {
            result.error("clipboard_unavailable", "无法复制到剪贴板。", null);
        }
    }

    static void expire(Context context) {
        if (marker == null || SystemClock.elapsedRealtime() < deadline) return;
        try {
            ClipboardManager clipboard = context.getSystemService(ClipboardManager.class);
            ClipDescription current = clipboard.getPrimaryClipDescription();
            if (current == null) return;
            PersistableBundle extras = current.getExtras();
            if (extras != null && marker.equals(extras.getString(OWNER))) {
                if (Build.VERSION.SDK_INT >= 28) clipboard.clearPrimaryClip();
                else clipboard.setPrimaryClip(ClipData.newPlainText("", ""));
            }
            marker = null;
        } catch (SecurityException ignored) {
            // Android may deny background clipboard access. Retry on foreground.
        }
    }
}
