package org.example.mixiang;

import java.text.SimpleDateFormat;
import java.util.HashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import org.json.JSONArray;

/** Pending reminders, without vault IDs, names or credentials. An all-day
 * deadline is a local calendar date at 09:00 even if the device changes zones. */
final class ExpirySchedule {
    final JSONArray remaining = new JSONArray();
    long next = Long.MAX_VALUE;
    int due;

    static JSONArray encode(List<Map<String, Object>> entries) {
        JSONArray result = new JSONArray();
        if (entries != null) for (Map<String, Object> entry : entries) {
            boolean advance = Boolean.TRUE.equals(entry.get("advance"));
            if (entry.get("localDay") instanceof String day) {
                result.put((advance ? "-" : "") + day);
            } else {
                long at = ((Number) entry.get("time")).longValue();
                result.put(advance ? -at : at);
            }
        }
        return result;
    }

    ExpirySchedule(String pending, JSONArray replacement, long now) {
        JSONArray old;
        try { old = new JSONArray(pending); }
        catch (Exception ignored) { old = new JSONArray(); }
        // A delayed alarm can race an unlock. Only notify previously scheduled
        // events that are still present, once each, even if dates coincide.
        Map<Object, Integer> counts = new HashMap<>();
        for (int i = 0; i < old.length(); i++) {
            Object entry = old.opt(i);
            counts.put(entry, counts.getOrDefault(entry, 0) + 1);
        }
        JSONArray current = replacement == null ? old : replacement;
        SimpleDateFormat day = new SimpleDateFormat("yyyy-MM-dd HH:mm", Locale.ROOT);
        day.setLenient(false);
        for (int i = 0; i < current.length(); i++) {
            Object entry = current.opt(i);
            long at;
            if (entry instanceof String local) {
                if (local.startsWith("-")) local = local.substring(1);
                try { at = day.parse(local + " 09:00").getTime(); }
                catch (Exception ignored) { continue; }
            } else if (entry instanceof Number time) {
                at = Math.abs(time.longValue());
            } else continue;
            if (at > now) {
                next = Math.min(next, at);
                remaining.put(entry);
            } else if (at > now - 86400000L && counts.getOrDefault(entry, 0) > 0) {
                due++;
                counts.put(entry, counts.get(entry) - 1);
            }
        }
    }
}
