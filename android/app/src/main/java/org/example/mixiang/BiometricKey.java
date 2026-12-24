package org.example.mixiang;

import android.os.Build;
import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;
import android.util.Base64;
import androidx.biometric.BiometricManager;
import androidx.biometric.BiometricPrompt;
import androidx.fragment.app.FragmentActivity;
import java.io.File;
import java.io.FileOutputStream;
import java.security.KeyStore;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** The app and the autofill picker both require a fresh biometric operation
 * to use the non-exportable key. The prompt alone never authorizes a read. */
final class BiometricKey {
    interface Reply { void finish(String base64Key, boolean success); }
    private static final String ALIAS = "mixiang.biometric.v1";
    private static final int STRONG = BiometricManager.Authenticators.BIOMETRIC_STRONG;
    private final FragmentActivity activity;
    private final AtomicFile sealed;
    private BiometricPrompt prompt;
    private Reply pending;
    private byte[] plain;

    BiometricKey(FragmentActivity activity) {
        this.activity = activity;
        sealed = new AtomicFile(new File(activity.getNoBackupFilesDir(), "biometric.v1"));
    }

    boolean available() {
        return BiometricManager.from(activity).canAuthenticate(STRONG)
                == BiometricManager.BIOMETRIC_SUCCESS;
    }

    private KeyStore store() throws Exception {
        KeyStore keys = KeyStore.getInstance("AndroidKeyStore");
        keys.load(null);
        return keys;
    }

    void clear() throws Exception {
        cancel();
        store().deleteEntry(ALIAS);
        sealed.delete();
    }

    void cancel() {
        BiometricPrompt active = prompt;
        complete(null, false);
        if (active != null) active.cancelAuthentication();
    }

    private void complete(String value, boolean success) {
        Reply target = pending;
        pending = null;
        prompt = null;
        if (plain != null) Arrays.fill(plain, (byte) 0);
        plain = null;
        if (target != null) target.finish(value, success);
    }

    void authenticate(String secret, Reply reply) {
        if (pending != null) { reply.finish(null, false); return; }
        pending = reply;
        try {
            if (!available()) throw new IllegalStateException();
            boolean enroll = secret != null;
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            final byte[] wrapped;
            if (enroll) {
                plain = Base64.decode(secret, Base64.NO_WRAP);
                if (plain.length != 32) throw new IllegalArgumentException();
                KeyGenerator generator = KeyGenerator.getInstance("AES", "AndroidKeyStore");
                KeyGenParameterSpec.Builder spec = new KeyGenParameterSpec.Builder(ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256).setUserAuthenticationRequired(true)
                    .setInvalidatedByBiometricEnrollment(true);
                if (Build.VERSION.SDK_INT >= 30) {
                    spec.setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG);
                }
                generator.init(spec.build());
                cipher.init(Cipher.ENCRYPT_MODE, generator.generateKey());
                wrapped = null;
            } else {
                wrapped = sealed.readFully();
                if (wrapped.length != 60) throw new IllegalStateException();
                SecretKey key = (SecretKey) store().getKey(ALIAS, null);
                cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(128, wrapped, 0, 12));
            }
            prompt = new BiometricPrompt(activity, activity::runOnUiThread,
                    new BiometricPrompt.AuthenticationCallback() {
                @Override public void onAuthenticationError(int code, CharSequence text) {
                    if (pending == reply) complete(null, false);
                }
                @Override public void onAuthenticationSucceeded(BiometricPrompt.AuthenticationResult auth) {
                    if (pending != reply) return;
                    try {
                        Cipher granted = auth.getCryptoObject().getCipher();
                        if (granted != cipher) throw new IllegalStateException();
                        if (enroll) {
                            byte[] iv = granted.getIV();
                            byte[] body = granted.doFinal(plain);
                            if (iv.length != 12 || body.length != 48) throw new IllegalStateException();
                            FileOutputStream out = sealed.startWrite();
                            try {
                                out.write(iv);
                                out.write(body);
                                sealed.finishWrite(out);
                            } catch (Exception ex) {
                                sealed.failWrite(out);
                                throw ex;
                            }
                            complete(null, true);
                        } else {
                            plain = granted.doFinal(wrapped, 12, wrapped.length - 12);
                            if (plain.length != 32) throw new IllegalStateException();
                            complete(Base64.encodeToString(plain, Base64.NO_WRAP), true);
                        }
                    } catch (Exception ex) { complete(null, false); }
                }
            });
            BiometricPrompt.PromptInfo info = new BiometricPrompt.PromptInfo.Builder()
                    .setTitle(enroll ? "启用秘箱生物识别" : "解锁秘箱")
                    .setNegativeButtonText("取消").setAllowedAuthenticators(STRONG).build();
            prompt.authenticate(info, new BiometricPrompt.CryptoObject(cipher));
        } catch (Exception ex) { complete(null, false); }
    }
}
