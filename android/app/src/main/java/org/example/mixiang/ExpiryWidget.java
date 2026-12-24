package org.example.mixiang;

import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.util.AtomicFile;
import android.widget.RemoteViews;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Calendar;
import java.util.Date;
import java.util.Locale;
import org.json.JSONArray;
import org.json.JSONObject;

public final class ExpiryWidget extends AppWidgetProvider {
    private static AtomicFile cache(Context c) {
        return new AtomicFile(new File(c.getNoBackupFilesDir(), "widget-deadlines.json"));
    }
    private static int[] ids(Context c) {
        return AppWidgetManager.getInstance(c).getAppWidgetIds(new ComponentName(c, ExpiryWidget.class));
    }
    static synchronized void publish(Context c, JSONObject data) throws Exception {
        AtomicFile file = cache(c);
        if (data == null || ids(c).length == 0) {
            file.delete();
        } else {
            FileOutputStream out = file.startWrite();
            try {
                out.write(data.toString().getBytes(StandardCharsets.UTF_8));
                file.finishWrite(out);
            } catch (Exception ex) {
                file.failWrite(out);
                throw ex;
            }
        }
        updateAll(c);
    }

    private static final class Row {
        final long end;
        final String title;
        Row(long end, String title) { this.end = end; this.title = title; }
    }
    private static String summary(Context c) {
        try {
            JSONObject data = new JSONObject(new String(cache(c).readFully(), StandardCharsets.UTF_8));
            JSONArray items = data.getJSONArray("items");
            SimpleDateFormat day = new SimpleDateFormat("yyyy-MM-dd", Locale.ROOT);
            SimpleDateFormat shortDay = new SimpleDateFormat("MM/dd", Locale.ROOT);
            day.setLenient(false);
            long now = System.currentTimeMillis();
            ArrayList<Row> rows = new ArrayList<>();
            int overdue = 0;
            for (int i = 0; i < items.length(); i++) {
                JSONObject item = items.getJSONObject(i);
                long end, display;
                if (item.has("day")) {
                    Calendar boundary = Calendar.getInstance();
                    boundary.setTime(day.parse(item.getString("day")));
                    display = boundary.getTimeInMillis();
                    boundary.add(Calendar.DATE, 1);
                    end = boundary.getTimeInMillis();
                } else {
                    display = end = item.getLong("at");
                }
                if (end <= now) { overdue++; continue; }
                rows.add(new Row(end, shortDay.format(new Date(display)) + "   " +
                        item.getString("title").replace('\n',' ')));
            }
            rows.sort((a,b) -> Long.compare(a.end,b.end));
            StringBuilder result = new StringBuilder();
            if (overdue > 0) result.append("已到期  ").append(overdue).append(" 项\n");
            for (int i = 0; i < Math.min(rows.size(), 3); i++) result.append(rows.get(i).title).append('\n');
            return result.length() == 0 ? "暂无到期项目" : result.toString().trim();
        } catch (Exception ex) { return "打开并解锁秘箱以更新"; }
    }

    static synchronized void updateAll(Context c) {
        int[] widgets = ids(c);
        if (widgets.length == 0) return;
        RemoteViews views = new RemoteViews(c.getPackageName(), R.layout.expiry_widget);
        views.setTextViewText(R.id.deadline_rows, summary(c));
        views.setOnClickPendingIntent(R.id.deadline_root, ExpiryAlarms.open(c));
        AppWidgetManager.getInstance(c).updateAppWidget(widgets, views);
    }
    @Override public void onUpdate(Context c, AppWidgetManager manager, int[] ids) { updateAll(c); }
    @Override public void onDisabled(Context c) {
        synchronized (ExpiryWidget.class) { cache(c).delete(); }
    }
}
