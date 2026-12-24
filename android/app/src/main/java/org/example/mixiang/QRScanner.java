package org.example.mixiang;

import android.Manifest;
import android.app.Activity;
import android.app.Dialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;
import android.graphics.Color;
import android.graphics.ImageFormat;
import android.hardware.camera2.CameraCaptureSession;
import android.hardware.camera2.CameraCharacteristics;
import android.hardware.camera2.CameraDevice;
import android.hardware.camera2.CameraManager;
import android.hardware.camera2.CaptureRequest;
import android.hardware.camera2.params.StreamConfigurationMap;
import android.media.Image;
import android.media.ImageReader;
import android.net.Uri;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Size;
import android.view.Gravity;
import android.view.Surface;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;
import com.google.zxing.PlanarYUVLuminanceSource;
import com.google.zxing.RGBLuminanceSource;
import io.flutter.plugin.common.MethodChannel;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.ByteBuffer;
import java.util.Arrays;
import java.util.List;

/** No third-party scanner, camera intent or broad photo-library access. */
final class QRScanner {
    private static final int CAMERA = 0x5a22, PICK = 0x5a23;
    private final Activity activity;
    private final Handler main = new Handler(Looper.getMainLooper());
    private Request current;
    private boolean choosing, requesting;

    QRScanner(Activity activity) { this.activity = activity; }

    void read(String mode, MethodChannel.Result reply) {
        if ("cancel".equals(mode)) {
            if (current != null) current.finish(null, null);
            reply.success(null);
            return;
        }
        if (current != null || requesting || choosing) {
            reply.error("qr_busy", "已有扫码操作进行中。", null);
            return;
        }
        current = new Request(reply);
        if ("file".equals(mode)) {
            try {
                choosing = true;
                activity.startActivityForResult(new Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE).setType("image/*")
                        .putExtra(Intent.EXTRA_LOCAL_ONLY, true), PICK);
            } catch (RuntimeException ex) {
                choosing = false;
                current.finish(null, "未能打开系统图片选择器。");
            }
        } else if ("camera".equals(mode)) {
            if (activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                current.showCamera();
            } else {
                requesting = true;
                try {
                    activity.requestPermissions(new String[] { Manifest.permission.CAMERA }, CAMERA);
                } catch (RuntimeException ex) {
                    requesting = false;
                    current.finish(null, "无法请求相机权限，请从图片导入。");
                }
            }
        } else {
            current.finish(null, "无法识别扫码方式。");
        }
    }

    boolean permission(int code) {
        if (code != CAMERA) return false;
        if (!requesting) return true;
        requesting = false;
        if (current != null) {
            if (activity.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
                current.showCamera();
            } else {
                current.finish(null, "请在系统设置中允许使用相机，或从图片导入。");
            }
        }
        return true;
    }

    boolean complete(int code, int status, Intent data) {
        if (code != PICK) return false;
        if (!choosing) return true;
        choosing = false;
        if (current == null) return true;
        Uri uri = data == null ? null : data.getData();
        if (status != Activity.RESULT_OK || uri == null) current.finish(null, null);
        else if (!"content".equals(uri.getScheme())) current.finish(null, "无法读取这张图片。");
        else current.photo(uri);
        return true;
    }

    void background() {
        if (!choosing) dispose();
    }

    void dispose() {
        if (current != null) current.finish(null, null);
    }

    private final class Request {
        final MethodChannel.Result reply;
        Dialog dialog;
        HandlerThread frames;
        ImageReader reader;
        CameraDevice camera;
        CameraCaptureSession session;
        long lastFrame;
        volatile boolean closed;
        final Runnable timeout = () -> finish(null, "未识别到二维码，请重试或手动输入设置密钥。");

        Request(MethodChannel.Result reply) { this.reply = reply; }

        void photo(Uri uri) {
            main.postDelayed(timeout, 15_000);
            new Thread(() -> {
                try (InputStream input = activity.getContentResolver().openInputStream(uri)) {
                    // One bounded read, then a sampled decode of the same bytes. A
                    // provider cannot swap in a much larger image between reads.
                    ByteArrayOutputStream encoded = new ByteArrayOutputStream();
                    byte[] buffer = new byte[16384];
                    int count;
                    while (!closed && (count = input.read(buffer)) != -1) {
                        if (encoded.size() + count > 12 * 1024 * 1024) throw new IOException();
                        encoded.write(buffer, 0, count);
                    }
                    if (closed) return;
                    String text = decodeImage(encoded.toByteArray());
                    main.post(() -> finish(text, text == null ? "图片中未找到二维码。" : null));
                } catch (Exception | OutOfMemoryError ex) {
                    main.post(() -> finish(null, "无法读取图片，请选取 12 MiB 以内的清晰二维码。"));
                }
            }, "note-qr-image").start();
        }

        private String decodeImage(byte[] bytes) throws IOException {
            BitmapFactory.Options options = new BitmapFactory.Options();
            options.inJustDecodeBounds = true;
            BitmapFactory.decodeByteArray(bytes, 0, bytes.length, options);
            if (options.outWidth < 1 || options.outHeight < 1 ||
                    Math.max(options.outWidth, options.outHeight) > 32768) throw new IOException();
            options.inSampleSize = 1;
            while (Math.max(options.outWidth, options.outHeight) / options.inSampleSize > 2048) {
                options.inSampleSize *= 2;
            }
            options.inJustDecodeBounds = false;
            Bitmap image = BitmapFactory.decodeByteArray(bytes, 0, bytes.length, options);
            if (image == null) throw new IOException();
            int width = image.getWidth(), height = image.getHeight();
            int[] pixels = new int[width * height];
            try {
                image.getPixels(pixels, 0, width, 0, 0, width, height);
            } finally {
                image.recycle();
            }
            return QRDecoder.read(new RGBLuminanceSource(width, height, pixels));
        }

        private void unavailable() {
            finish(null, "无法使用相机，请检查相机权限或从图片导入。");
        }

        void showCamera() {
            try {
                CameraManager manager = activity.getSystemService(CameraManager.class);
                String id = null;
                for (String candidate : manager.getCameraIdList()) {
                    if (id == null) id = candidate;
                    Integer facing = manager.getCameraCharacteristics(candidate)
                            .get(CameraCharacteristics.LENS_FACING);
                    if (Integer.valueOf(CameraCharacteristics.LENS_FACING_BACK).equals(facing)) {
                        id = candidate;
                        break;
                    }
                }
                if (id == null) throw new IOException();
                StreamConfigurationMap map = manager.getCameraCharacteristics(id)
                        .get(CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP);
                Size best = null;
                List<Size> supported = Arrays.asList(map.getOutputSizes(SurfaceHolder.class));
                for (Size size : map.getOutputSizes(ImageFormat.YUV_420_888)) {
                    if (size.getWidth() > 1280 || size.getHeight() > 960 || !supported.contains(size)) continue;
                    if (best == null || size.getWidth() > best.getWidth()) best = size;
                }
                if (best == null) throw new IOException();
                frames = new HandlerThread("totp-camera");
                frames.start();
                reader = ImageReader.newInstance(best.getWidth(), best.getHeight(), ImageFormat.YUV_420_888, 2);
                reader.setOnImageAvailableListener(this::frame, new Handler(frames.getLooper()));
                preview(manager, id, best);
                main.postDelayed(timeout, 90_000);
            } catch (Exception ex) {
                unavailable();
            }
        }

        private void preview(CameraManager manager, String id, Size size) {
            dialog = new Dialog(activity, android.R.style.Theme_Material_NoActionBar);
            dialog.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
            dialog.setOnCancelListener(d -> finish(null, null));
            LinearLayout layout = new LinearLayout(activity);
            layout.setOrientation(LinearLayout.VERTICAL);
            layout.setFitsSystemWindows(true);
            layout.setBackgroundColor(Color.BLACK);
            TextView help = new TextView(activity);
            help.setText("将动态验证码的二维码放入取景框");
            help.setTextSize(17);
            help.setTextColor(Color.WHITE);
            help.setGravity(Gravity.CENTER);
            help.setPadding(12, 48, 12, 24);
            layout.addView(help);
            FrameLayout frame = new FrameLayout(activity);
            layout.addView(frame, new LinearLayout.LayoutParams(-1, 0, 1f));
            SurfaceView surface = new SurfaceView(activity);
            surface.setSecure(true);
            frame.addView(surface);
            frame.addOnLayoutChangeListener((view, left, top, right, bottom, l, t, r, b) -> {
                int width = right - left, height = bottom - top;
                if (width == 0 || height == 0) return;
                double ratio = (double) size.getWidth() / size.getHeight();
                if (width < height) ratio = 1 / ratio;
                int w = Math.min(width, (int) (height * ratio));
                surface.setLayoutParams(new FrameLayout.LayoutParams(w, (int) (w / ratio), Gravity.CENTER));
            });
            surface.getHolder().setFixedSize(size.getWidth(), size.getHeight());
            surface.getHolder().addCallback(new SurfaceHolder.Callback() {
                @Override public void surfaceCreated(SurfaceHolder holder) {
                    if (!closed) open(manager, id, holder.getSurface());
                }
                @Override public void surfaceChanged(SurfaceHolder holder, int format, int w, int h) {}
                @Override public void surfaceDestroyed(SurfaceHolder holder) { finish(null, null); }
            });
            Button cancel = new Button(activity);
            cancel.setText("取消扫码");
            cancel.setOnClickListener(v -> finish(null, null));
            layout.addView(cancel);
            dialog.setContentView(layout);
            dialog.show();
        }

        private void open(CameraManager manager, String id, Surface preview) {
            try {
                if (activity.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) {
                    unavailable();
                    return;
                }
                manager.openCamera(id, new CameraDevice.StateCallback() {
                    @Override public void onOpened(CameraDevice device) {
                        if (closed) {
                            device.close();
                            return;
                        }
                        camera = device;
                        startPreview(preview);
                    }
                    @Override public void onDisconnected(CameraDevice device) { device.close(); unavailable(); }
                    @Override public void onError(CameraDevice device, int error) { device.close(); unavailable(); }
                }, main);
            } catch (Exception ex) {
                unavailable();
            }
        }

        private void startPreview(Surface preview) {
            try {
                CaptureRequest.Builder request = camera.createCaptureRequest(CameraDevice.TEMPLATE_PREVIEW);
                request.addTarget(preview);
                request.addTarget(reader.getSurface());
                camera.createCaptureSession(Arrays.asList(preview, reader.getSurface()),
                        new CameraCaptureSession.StateCallback() {
                    @Override public void onConfigured(CameraCaptureSession value) {
                        if (closed) {
                            value.close();
                            return;
                        }
                        session = value;
                        try { session.setRepeatingRequest(request.build(), null, main); }
                        catch (Exception ex) { unavailable(); }
                    }
                    @Override public void onConfigureFailed(CameraCaptureSession value) { unavailable(); }
                }, main);
            } catch (Exception ex) {
                unavailable();
            }
        }

        private void frame(ImageReader images) {
            if (closed) return;
            try (Image image = images.acquireLatestImage()) {
                if (image == null || SystemClock.elapsedRealtime() - lastFrame < 180) return;
                lastFrame = SystemClock.elapsedRealtime();
                Image.Plane y = image.getPlanes()[0];
                int width = image.getWidth(), height = image.getHeight();
                ByteBuffer data = y.getBuffer();
                byte[] rows = new byte[width * height];
                for (int row = 0; row < height; row++) {
                    data.position(row * y.getRowStride());
                    data.get(rows, row * width, width);
                }
                String text = QRDecoder.read(new PlanarYUVLuminanceSource(rows, width, height,
                        0, 0, width, height, false));
                if (text != null && !closed) main.post(() -> finish(text, null));
            } catch (RuntimeException ex) {
                if (!closed) main.post(this::unavailable);
            }
        }

        void finish(String text, String error) {
            if (current != this || closed) return;
            closed = true;
            current = null;
            main.removeCallbacks(timeout);
            if (session != null) session.close();
            if (camera != null) camera.close();
            if (reader != null) {
                reader.setOnImageAvailableListener(null, null);
                // Closing an ImageReader invalidates the native buffers of any
                // outstanding images. Release it after the frame callback exits.
                new Handler(frames.getLooper()).post(reader::close);
            }
            if (frames != null) frames.quitSafely();
            if (dialog != null) dialog.dismiss();
            if (error == null) reply.success(text);
            else reply.error("qr_unavailable", error, null);
        }
    }
}
