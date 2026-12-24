package org.example.mixiang;

import android.Manifest;
import android.app.Activity;
import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.os.Build;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.util.List;
import java.util.Map;
import org.json.JSONArray;

/** Only times and advance flags survive a reboot. A single pending alarm
 * covers all vault items, including items added during a sync. */
public final class ExpiryAlarms extends BroadcastReceiver {
    private static final int REQUEST_PERMISSION = 14112;
    private static final String CHANNEL = "mixiang.expiry";
    private static final String ACTION = "org.example.mixiang.EXPIRY";
    private MethodChannel.Result waiting;

    private static SharedPreferences prefs(Context c) {
        return c.getSharedPreferences("deadlineSchedule", Context.MODE_PRIVATE);
    }

    static PendingIntent open(Context c) {
        return PendingIntent.getActivity(c, 101, new Intent(c, MainActivity.class)
                .setAction(ACTION).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
    }

    static boolean opensList(Intent intent) {
        return intent != null && ACTION.equals(intent.getAction());
    }

    private static NotificationManager manager(Context c) {
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (Build.VERSION.SDK_INT >= 26) {
            NotificationChannel channel = new NotificationChannel(CHANNEL, "到期提醒", NotificationManager.IMPORTANCE_DEFAULT);
            channel.setLockscreenVisibility(Notification.VISIBILITY_PRIVATE);
            nm.createNotificationChannel(channel);
        }
        return nm;
    }

    private static String permission(Context c) {
        if (Build.VERSION.SDK_INT >= 33 && c.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED) {
            return prefs(c).getBoolean("requested", false) ? "denied" : "notDetermined";
        }
        NotificationManager nm = manager(c);
        if (!nm.areNotificationsEnabled()) return "denied";
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CHANNEL).getImportance()
                == NotificationManager.IMPORTANCE_NONE) return "denied";
        return "authorized";
    }

    void handle(Activity activity, MethodCall call, MethodChannel.Result result) {
        if ("reconcile".equals(call.method)) {
            List<Map<String, Object>> entries = call.argument("entries");
            long now = System.currentTimeMillis();
            JSONArray schedule = new JSONArray();
            if (entries != null) for (Map<String, Object> entry : entries) {
                long at = ((Number)entry.get("time")).longValue();
                if (at > now) schedule.put(Boolean.TRUE.equals(entry.get("advance")) ? -at : at);
            }
            prefs(activity).edit().putString("times", schedule.toString()).apply();
            dispatch(activity);
            if (waiting == null && schedule.length() > 0 && Build.VERSION.SDK_INT >= 33
                    && Boolean.TRUE.equals(call.argument("requestPermission"))
                    && "notDetermined".equals(permission(activity))) {
                waiting = result;
                prefs(activity).edit().putBoolean("requested", true).apply();
                activity.requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, REQUEST_PERMISSION);
                return;
            }
        }
        result.success(permission(activity));
    }

    boolean permissionResult(Activity activity, int code) {
        if (code != REQUEST_PERMISSION) return false;
        MethodChannel.Result reply = waiting;
        waiting = null;
        if (reply != null) reply.success(permission(activity));
        return true;
    }

    @Override public void onReceive(Context context, Intent intent) {
        dispatch(context);
        ExpiryWidget.updateAll(context);
    }

    private static void dispatch(Context c) {
        AlarmManager am = c.getSystemService(AlarmManager.class);
        PendingIntent alarm = PendingIntent.getBroadcast(c, 11, new Intent(c, ExpiryAlarms.class),
                PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        JSONArray entries;
        try { entries = new JSONArray(prefs(c).getString("times", "[]")); }
        catch (Exception ex) { entries = new JSONArray(); }
        long next = Long.MAX_VALUE, now = System.currentTimeMillis();
        int due = 0, upcoming = 0;
        JSONArray remaining = new JSONArray();
        for (int i = 0; i < entries.length(); i++) {
            long entry = entries.optLong(i, 0);
            long time = Math.abs(entry);
            if (time > now) {
                next = Math.min(time, next);
                remaining.put(entry);
            } else if (time > now - 86400000L) {
                if (entry < 0) upcoming++; else due++;
            }
        }
        if (remaining.length() != entries.length()) {
            prefs(c).edit().putString("times", remaining.toString()).apply();
        }
        if (next == Long.MAX_VALUE) am.cancel(alarm);
        else am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, next, alarm);
        if ((due + upcoming) == 0 || !"authorized".equals(permission(c))) return;
        Notification.Builder builder = Build.VERSION.SDK_INT >= 26
                ? new Notification.Builder(c, CHANNEL) : new Notification.Builder(c);
        Notification notice = builder.setSmallIcon(android.R.drawable.ic_lock_idle_alarm)
                .setContentTitle("秘箱 · 到期提醒")
                .setContentText("有 " + (due + upcoming) + " 项已到期或即将到期，请解锁查看")
                .setContentIntent(open(c)).setAutoCancel(true)
                .setVisibility(Notification.VISIBILITY_PRIVATE).build();
        try { manager(c).notify(201, notice); } catch (SecurityException ignored) { }
    }
}
