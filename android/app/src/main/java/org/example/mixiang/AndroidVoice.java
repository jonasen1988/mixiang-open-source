package org.example.mixiang;

import android.Manifest;
import android.app.Activity;
import android.content.pm.PackageManager;
import android.media.AudioAttributes;
import android.media.MediaDataSource;
import android.media.MediaMetadataRetriever;
import android.media.MediaPlayer;
import android.media.MediaRecorder;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.io.File;
import java.io.IOException;
import java.io.RandomAccessFile;
import java.util.Arrays;
import java.util.Collections;
import java.util.HashMap;

/** A single foreground operation, owned by the token of the visible note. */
final class AndroidVoice {
    private static final int PERMISSION = 0x5a21;
    private static final int BYTE_LIMIT = 4 * 1024 * 1024;
    private static final int MAX_MS = 600_000;
    private final Activity activity;
    private final Handler main = new Handler(Looper.getMainLooper());
    private MethodChannel channel;
    private Session current;
    private boolean requesting;
    private MethodChannel.Result permissionOnly;

    AndroidVoice(Activity activity) {
        this.activity = activity;
    }

    void register(BinaryMessenger messenger) {
        channel = new MethodChannel(messenger, "vault/voice");
        channel.setMethodCallHandler(this::handle);
    }

    private void handle(MethodCall call, MethodChannel.Result result) {
        if ("recordPermission".equals(call.method)) {
            if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                    == PackageManager.PERMISSION_GRANTED) {
                result.success(true);
            } else if (requesting || current != null) {
                result.error("voice_busy", "请先结束当前语音操作。", null);
            } else {
                permissionOnly = result;
                requestMicrophone();
            }
            return;
        }
        String token = call.argument("token");
        if (token == null || token.isEmpty()) {
            result.error("voice_invalid", "语音请求无效。", null);
            return;
        }
        if ("cancel".equals(call.method) || "stopRecording".equals(call.method)) {
            if (current != null && current.token.equals(token)) {
                if ("stopRecording".equals(call.method)) current.stopRecording();
                else current.cancel();
            }
            result.success(null);
            return;
        }
        if (current != null || requesting) {
            result.error("voice_busy", "请先结束当前语音操作。", null);
            return;
        }
        boolean record = "record".equals(call.method);
        boolean transcribe = "transcribe".equals(call.method);
        if (!record && !transcribe && !"play".equals(call.method)) {
            result.notImplemented();
            return;
        }
        if (transcribe && Build.VERSION.SDK_INT < 33) {
            result.error("voice_unavailable", "本机录音转写需要 Android 13 或更高版本。", null);
            return;
        }
        byte[] bytes = call.argument("bytes");
        if (!record && (bytes == null || bytes.length == 0 || bytes.length > BYTE_LIMIT)) {
            result.error("voice_invalid", "录音数据缺失或超过大小限制。", null);
            return;
        }
        Integer limit = call.argument("maxBytes");
        current = new Session(token, result, bytes, Math.min(limit == null ? BYTE_LIMIT : limit, BYTE_LIMIT));
        if (!record && !transcribe) {
            current.play();
        } else if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                == PackageManager.PERMISSION_GRANTED) {
            current.start();
        } else {
            requestMicrophone();
        }
    }

    private void requestMicrophone() {
        requesting = true;
        try {
            activity.requestPermissions(new String[] {Manifest.permission.RECORD_AUDIO}, PERMISSION);
        } catch (RuntimeException ex) {
            requesting = false;
            if (permissionOnly != null) {
                permissionOnly.success(false);
                permissionOnly = null;
            } else if (current != null) current.fail("无法请求麦克风权限，请在系统设置中开启。");
        }
    }

    boolean permission(int code) {
        if (code != PERMISSION) return false;
        if (!requesting) return true;
        requesting = false;
        boolean granted = activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                    == PackageManager.PERMISSION_GRANTED;
        if (permissionOnly != null) {
            permissionOnly.success(granted);
            permissionOnly = null;
        } else if (current != null) {
            if (granted) current.start();
            else current.fail("请在系统设置中允许访问麦克风。");
        }
        return true;
    }

    void background() {
        if (current != null) current.stopRecording();
    }

    void dispose() {
        if (current != null) current.cancel();
        if (permissionOnly != null) {
            permissionOnly.success(false);
            permissionOnly = null;
        }
        if (channel != null) channel.setMethodCallHandler(null);
    }

    private final class Session {
        final String token;
        final MethodChannel.Result reply;
        final int limit;
        final Clip clip;
        MediaRecorder recorder;
        MediaPlayer player;
        LocalTranscript transcript;
        RandomAccessFile output;
        final Runnable timeout = this::stopRecording;

        Session(String token, MethodChannel.Result reply, byte[] bytes, int limit) {
            this.token = token;
            this.reply = reply;
            this.limit = limit;
            this.clip = bytes == null ? null : new Clip(bytes);
        }

        void start() {
            if (clip != null) {
                try {
                    transcript = new LocalTranscript(activity, this::succeed, this::fail);
                    transcript.start(clip);
                } catch (Exception ex) {
                    fail("请检查此设备是否支持本机中文语音识别。");
                }
                return;
            }
            if (limit < 64 * 1024) {
                fail("这篇备忘录的录音空间已满。");
                return;
            }
            try {
                // Unlink the empty file before the recorder sees it. Even a process
                // crash leaves no readable clip in the app cache or a device backup.
                File path = File.createTempFile("voice-", ".m4a", activity.getCacheDir());
                output = new RandomAccessFile(path, "rw");
                if (!path.delete()) throw new IOException();
                recorder = Build.VERSION.SDK_INT >= 31 ? new MediaRecorder(activity) : new MediaRecorder();
                recorder.setAudioSource(MediaRecorder.AudioSource.MIC);
                recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4);
                recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC);
                recorder.setAudioChannels(1);
                recorder.setAudioSamplingRate(16000);
                recorder.setAudioEncodingBitRate(32000);
                recorder.setMaxFileSize(limit);
                recorder.setOutputFile(output.getFD());
                recorder.setOnErrorListener((r, what, extra) -> fail("录音被系统中断。"));
                recorder.setOnInfoListener((r, what, extra) -> {
                    if (what == MediaRecorder.MEDIA_RECORDER_INFO_MAX_FILESIZE_REACHED) stopRecording();
                });
                recorder.prepare();
                recorder.start();
                // Reserve headroom for MP4 frames and finalization. The actual
                // byte length is checked again before delivering the recording.
                main.postDelayed(timeout, Math.min(MAX_MS, (limit - 48 * 1024L) * 1000 / 4800));
                channel.invokeMethod("recordingStarted", Collections.singletonMap("token", token));
            } catch (Exception ex) {
                fail("无法开始录音，请检查麦克风和可用空间。");
            }
        }

        void stopRecording() {
            if (this != current) return;
            if (recorder == null) {
                cancel();
                return;
            }
            try {
                recorder.stop();
                int size = Math.toIntExact(output.length());
                if (size <= 0 || size > limit) throw new IOException();
                MediaMetadataRetriever metadata = new MediaMetadataRetriever();
                long duration;
                try {
                    metadata.setDataSource(output.getFD(), 0, size);
                    duration = Long.parseLong(metadata.extractMetadata(
                            MediaMetadataRetriever.METADATA_KEY_DURATION));
                } finally {
                    metadata.release();
                }
                if (duration <= 0) throw new IOException();
                byte[] bytes = new byte[size];
                output.seek(0);
                output.readFully(bytes);
                HashMap<String, Object> answer = new HashMap<>();
                answer.put("durationMs", (int) Math.min(MAX_MS, duration));
                answer.put("bytes", bytes);
                succeed(answer);
            } catch (Exception ex) {
                fail("未能保存这段录音，请重试或录制较短的内容。");
            }
        }

        void play() {
            try {
                player = new MediaPlayer();
                player.setAudioAttributes(new AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build());
                player.setOnErrorListener((p, what, extra) -> {
                    fail("无法播放这段录音。");
                    return true;
                });
                player.setOnCompletionListener(p -> succeed(null));
                player.setOnPreparedListener(p -> {
                    if (this != current) return;
                    try { p.start(); }
                    catch (RuntimeException ex) { fail("无法播放这段录音。"); }
                });
                player.setDataSource(clip);
                player.prepareAsync();
            } catch (Exception ex) {
                fail("无法播放这段录音。");
            }
        }

        void cancel() {
            if (release()) reply.error("voice_cancelled", "语音操作已取消。", null);
        }

        void fail(String message) {
            if (release()) reply.error("voice_unavailable", message, null);
        }

        void succeed(Object value) {
            if (release()) reply.success(value);
        }

        private boolean release() {
            if (current != this) return false;
            current = null;
            main.removeCallbacks(timeout);
            if (recorder != null) recorder.release();
            if (player != null) player.release();
            if (transcript != null) transcript.close();
            if (clip != null) clip.close();
            if (output != null) {
                try { output.close(); } catch (IOException ignored) {}
            }
            return true;
        }
    }

    /** In-memory source shared by MediaPlayer and the local speech decoder. */
    private static final class Clip extends MediaDataSource {
        private final byte[] bytes;
        Clip(byte[] bytes) { this.bytes = bytes; }

        @Override public long getSize() { return bytes.length; }

        @Override public synchronized int readAt(long position, byte[] buffer, int offset, int size) {
            if (size == 0) return 0;
            if (position < 0 || position >= bytes.length) return -1;
            int count = Math.min(size, bytes.length - (int) position);
            System.arraycopy(bytes, (int) position, buffer, offset, count);
            return count;
        }

        @Override public synchronized void close() { Arrays.fill(bytes, (byte) 0); }
    }
}
