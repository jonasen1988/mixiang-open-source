package org.example.mixiang;

import android.annotation.TargetApi;
import android.app.Activity;
import android.content.Intent;
import android.media.AudioFormat;
import android.media.MediaCodec;
import android.media.MediaDataSource;
import android.media.MediaExtractor;
import android.media.MediaFormat;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.speech.RecognitionListener;
import android.speech.RecognitionSupport;
import android.speech.RecognitionSupportCallback;
import android.speech.RecognizerIntent;
import android.speech.SpeechRecognizer;
import android.system.Os;
import android.system.OsConstants;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.ArrayList;
import java.util.Locale;
import java.util.function.Consumer;

/** API 33 is the first public Android speech API accepting a clip by file descriptor. */
@TargetApi(33)
final class LocalTranscript implements RecognitionListener {
    private static final String UNAVAILABLE =
            "本机转写需要支持录音输入的本地语音服务和已下载的中文语音包。";
    private final Activity activity;
    private final Consumer<String> success;
    private final Consumer<String> failure;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Runnable timeout = () -> fail("本机转写超时，请重试或选择较短的录音。");
    private final StringBuilder words = new StringBuilder();
    private SpeechRecognizer recognizer;
    private ParcelFileDescriptor audio;
    private volatile boolean closed;

    LocalTranscript(Activity activity, Consumer<String> success, Consumer<String> failure) {
        this.activity = activity;
        this.success = success;
        this.failure = failure;
    }

    void start(MediaDataSource clip) {
        if (!SpeechRecognizer.isOnDeviceRecognitionAvailable(activity)) {
            fail(UNAVAILABLE);
            return;
        }
        // Never create a general-purpose recognizer: PREFER_OFFLINE alone is only a hint.
        recognizer = SpeechRecognizer.createOnDeviceSpeechRecognizer(activity);
        recognizer.setRecognitionListener(this);
        main.postDelayed(timeout, 60_000);
        new Thread(() -> {
            ParcelFileDescriptor input = null;
            try {
                File path = File.createTempFile("pcm-", ".tmp", activity.getCacheDir());
                try (FileOutputStream output = new FileOutputStream(path)) {
                    input = ParcelFileDescriptor.open(path, ParcelFileDescriptor.MODE_READ_ONLY);
                    if (!path.delete()) throw new IOException();
                    int rate = decode(clip, output);
                    ParcelFileDescriptor source = input;
                    main.post(() -> listen(source, rate));
                    input = null; // the main thread owns it now
                }
            } catch (Exception ex) {
                main.post(() -> fail("无法读取录音，请选择较短的 AAC 录音。"));
            } finally {
                closeFile(input);
            }
        }, "note-pcm").start();
    }

    private void listen(ParcelFileDescriptor source, int rate) {
        if (closed) {
            closeFile(source);
            return;
        }
        audio = source;
        try {
            Intent intent = new Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
                    .putExtra(RecognizerIntent.EXTRA_LANGUAGE, "zh-CN")
                    .putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    .putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
                    .putExtra(RecognizerIntent.EXTRA_SEGMENTED_SESSION, RecognizerIntent.EXTRA_AUDIO_SOURCE)
                    .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, source)
                    .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
                    .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
                    .putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, rate);
            recognizer.checkRecognitionSupport(intent, activity.getMainExecutor(), new RecognitionSupportCallback() {
                @Override public void onError(int error) { fail(UNAVAILABLE); }

                @Override public void onSupportResult(RecognitionSupport support) {
                    if (closed) return;
                    for (String name : support.getInstalledOnDeviceLanguages()) {
                        Locale language = Locale.forLanguageTag(name.replace('_', '-'));
                        if (!"zh".equals(language.getLanguage()) ||
                                (!language.getCountry().isEmpty() && !"CN".equals(language.getCountry()))) continue;
                        try {
                            long duration = source.getStatSize() * 1000 / (rate * 2L);
                            main.removeCallbacks(timeout);
                            main.postDelayed(timeout, Math.min(930_000, Math.max(90_000, duration * 3 / 2 + 30_000)));
                            recognizer.startListening(intent);
                        } catch (RuntimeException ex) {
                            fail(UNAVAILABLE);
                        }
                        return;
                    }
                    fail(UNAVAILABLE);
                }
            });
        } catch (RuntimeException ex) {
            fail(UNAVAILABLE);
        }
    }

    // Both Apple and Android vault clients record mono AAC. Decode using the
    // negotiated rate so a 22.05 kHz Apple recording is not played at 16 kHz.
    private int decode(MediaDataSource clip, FileOutputStream output) throws IOException {
        MediaExtractor extractor = new MediaExtractor();
        MediaCodec decoder = null;
        try {
            extractor.setDataSource(clip);
            if (extractor.getTrackCount() != 1) throw new IOException();
            MediaFormat format = extractor.getTrackFormat(0);
            if (!MediaFormat.MIMETYPE_AUDIO_AAC.equals(format.getString(MediaFormat.KEY_MIME))) {
                throw new IOException();
            }
            int rate = monoRate(format);
            extractor.selectTrack(0);
            decoder = MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_AUDIO_AAC);
            decoder.configure(format, null, null, 0);
            decoder.start();
            MediaCodec.BufferInfo info = new MediaCodec.BufferInfo();
            boolean ended = false;
            long written = 0;
            long deadline = SystemClock.elapsedRealtime() + 60_000;
            byte[] chunk = new byte[8192];
            while (!closed && SystemClock.elapsedRealtime() < deadline) {
                int index = ended ? -1 : decoder.dequeueInputBuffer(10_000);
                if (index >= 0) {
                    int count = extractor.readSampleData(decoder.getInputBuffer(index), 0);
                    if (count < 0) {
                        ended = true;
                        decoder.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM);
                    } else {
                        decoder.queueInputBuffer(index, 0, count, extractor.getSampleTime(), 0);
                        extractor.advance();
                    }
                }
                index = decoder.dequeueOutputBuffer(info, 10_000);
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    MediaFormat actual = decoder.getOutputFormat();
                    if (written > 0 || actual.getInteger(MediaFormat.KEY_PCM_ENCODING,
                            AudioFormat.ENCODING_PCM_16BIT) != AudioFormat.ENCODING_PCM_16BIT) {
                        throw new IOException();
                    }
                    rate = monoRate(actual);
                } else if (index >= 0) {
                    written += info.size;
                    if (written > rate * 2L * 602) throw new IOException();
                    if (info.size > 0) {
                        ByteBuffer data = decoder.getOutputBuffer(index);
                        while (data.hasRemaining()) {
                            int n = Math.min(chunk.length, data.remaining());
                            data.get(chunk, 0, n);
                            output.write(chunk, 0, n);
                        }
                    }
                    decoder.releaseOutputBuffer(index, false);
                    if ((info.flags & MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0 && written > 0) {
                        return rate;
                    }
                }
            }
            throw new IOException();
        } finally {
            extractor.release();
            if (decoder != null) decoder.release();
        }
    }

    private static int monoRate(MediaFormat format) throws IOException {
        int rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE);
        if (rate < 8000 || rate > 48000 || format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) != 1) {
            throw new IOException();
        }
        return rate;
    }

    private void append(Bundle result) {
        if (closed || result == null) return;
        ArrayList<String> options = result.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION);
        if (options == null || options.isEmpty() || options.get(0) == null) return;
        String text = options.get(0).trim();
        if (!text.isEmpty()) {
            if (words.length() > 0) words.append('\n');
            words.append(text);
        }
    }

    @Override public void onResults(Bundle result) {
        append(result);
        onEndOfSegmentedSession();
    }

    @Override public void onSegmentResults(Bundle result) { append(result); }

    @Override public void onEndOfSegmentedSession() {
        if (closed) return;
        // Some recognizers ignore EXTRA_AUDIO_SOURCE. Never present ambient
        // speech as a transcript if the recognizer did not read our descriptor.
        try {
            if (Os.lseek(audio.getFileDescriptor(), 0, OsConstants.SEEK_CUR) == 0) {
                fail(UNAVAILABLE);
                return;
            }
        } catch (Exception ex) {
            fail(UNAVAILABLE);
            return;
        }
        if (words.length() == 0) fail("没有识别到清晰的语音。");
        else success.accept(words.toString());
    }

    @Override public void onError(int error) {
        fail(error == SpeechRecognizer.ERROR_NO_MATCH ? "没有识别到清晰的语音。" : UNAVAILABLE);
    }

    private void fail(String message) {
        if (!closed) failure.accept(message);
    }

    void close() {
        closed = true;
        main.removeCallbacks(timeout);
        if (recognizer != null) {
            try { recognizer.cancel(); } catch (RuntimeException ignored) {}
            try { recognizer.destroy(); } catch (RuntimeException ignored) {}
        }
        closeFile(audio);
    }

    private static void closeFile(ParcelFileDescriptor source) {
        if (source != null) try { source.close(); } catch (IOException ignored) {}
    }

    @Override public void onReadyForSpeech(Bundle params) {}
    @Override public void onBeginningOfSpeech() {}
    @Override public void onRmsChanged(float rms) {}
    @Override public void onBufferReceived(byte[] data) {}
    @Override public void onEndOfSpeech() {}
    @Override public void onPartialResults(Bundle result) {}
    @Override public void onEvent(int type, Bundle params) {}
}
