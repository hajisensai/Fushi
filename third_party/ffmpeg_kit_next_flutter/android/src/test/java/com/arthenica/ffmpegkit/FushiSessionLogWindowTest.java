package com.arthenica.ffmpegkit;

import static org.junit.Assert.*;
import java.util.ArrayList;
import java.util.List;
import org.junit.Test;

public class FushiSessionLogWindowTest {
    private static Log record(String text) {
        return new Log(7L, Level.AV_LOG_INFO, text);
    }

    @Test public void longRunKeepsMetadataAndSummaryWithinBothBudgets() {
        FushiSessionLogWindow window = new FushiSessionLogWindow(
                new String[]{"-i", "audio", "-f", "null", "-"});
        List<Log> logs = new ArrayList<>();
        logs.add(record("Stream #0:0"));
        String frame = "x".repeat(1024);
        for (int i = 0; i < 120000; i++) {
            logs.add(record(frame));
            if (i % 3 == 0) window.compact(logs);
        }
        for (int i = 0; i < 10000; i++) {
            logs.add(record(""));
            window.compact(logs);
        }
        logs.add(record("Summary: -21 LUFS"));
        window.compact(logs);
        assertEquals("Stream #0:0", logs.get(0).getMessage());
        assertEquals("Summary: -21 LUFS", logs.get(logs.size() - 1).getMessage());
        assertTrue(logs.size() <= FushiSessionLogWindow.MAX_RECORDS);
        assertTrue(logs.stream().mapToInt(l -> l.getMessage().length()).sum()
                <= FushiSessionLogWindow.MAX_CHARS);
    }

    @Test public void probeAndTableOutputRemainComplete() {
        for (String[] args : new String[][]{{"-hide_banner", "-i", "video"}, {"-filters"}}) {
            List<Log> logs = new ArrayList<>();
            Log data = record("s".repeat(400000));
            logs.add(data);
            new FushiSessionLogWindow(args).compact(logs);
            assertSame(data, logs.get(0));
        }
    }
}
