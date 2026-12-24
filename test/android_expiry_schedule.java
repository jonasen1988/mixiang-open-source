package org.example.mixiang;

import java.time.LocalDateTime;
import java.time.ZoneId;
import java.util.List;
import java.util.Map;
import java.util.TimeZone;

// Runs with the same android-all framework as android_autofill_interop.java.
class AndroidExpiryScheduleTest {
    public static void main(String[] args) {
        long now = 1800000000000L;
        var current = ExpirySchedule.encode(List.of(
            Map.of("time", now - 1), Map.of("time", now - 1),
            Map.of("time", now, "advance", true), Map.of("time", now + 1000)));
        var first = new ExpirySchedule("[]", current, now - 100);
        assert first.due == 0 && first.next == now - 1;
        var resumed = new ExpirySchedule(first.remaining.toString(), current, now);
        assert resumed.due == 3 && resumed.next == now + 1000;
        var alarm = new ExpirySchedule(resumed.remaining.toString(), null, now + 1);
        assert alarm.due == 0 && alarm.remaining.length() == 1;
        assert new ExpirySchedule(first.remaining.toString(), ExpirySchedule.encode(List.of()), now).due == 0;
        assert new ExpirySchedule(first.remaining.toString(), null, now + 90000000L).due == 0;
        var local = ExpirySchedule.encode(List.of(Map.of("localDay", "2030-03-10", "advance", true)));
        for (String zone : List.of("Asia/Shanghai", "America/Los_Angeles")) {
            TimeZone.setDefault(TimeZone.getTimeZone(zone));
            var schedule = new ExpirySchedule(local.toString(), null, now);
            assert schedule.next == LocalDateTime.of(2030, 3, 10, 9, 0).atZone(ZoneId.of(zone)).toInstant().toEpochMilli();
            assert new ExpirySchedule(local.toString(), null, schedule.next).due == 1;
        }
    }
}
