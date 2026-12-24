package org.example.mixiang;

import android.content.Context;
import android.util.AtomicFile;
import android.util.Base64;
import org.json.JSONArray;
import org.json.JSONObject;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.GCMParameterSpec;
import javax.crypto.spec.PBEKeySpec;
import javax.crypto.spec.SecretKeySpec;

/** On-disk representation is the same sealed projection as the Apple extension.
 * Never write plaintext identities or passwords to a provider index. */
final class AutofillStore {
    private static final int MAX = 32 * 1024 * 1024;
    private final AtomicFile snapshot;

    AutofillStore(Context context) {
        snapshot = new AtomicFile(new File(context.getNoBackupFilesDir(), "autofill.v1"));
    }
    boolean exists() { return snapshot.getBaseFile().isFile(); }

    void clear() throws Exception {
        synchronized (AutofillStore.class) {
            snapshot.delete();
            if (exists()) throw new java.io.IOException();
        }
    }

    void save(byte[] data) throws Exception {
        if (data == null || data.length > MAX) throw new IllegalArgumentException();
        synchronized (AutofillStore.class) {
            FileOutputStream out = snapshot.startWrite();
            try {
                out.write(data);
                snapshot.finishWrite(out);
            } catch (Exception ex) {
                snapshot.failWrite(out);
                throw ex;
            }
        }
    }

    byte[] read() throws Exception {
        synchronized (AutofillStore.class) {
            if (snapshot.getBaseFile().length() > MAX) throw new java.io.IOException();
            return snapshot.readFully();
        }
    }

    static JSONObject parse(byte[] data) throws Exception {
        JSONObject result = new JSONObject(new String(data, StandardCharsets.UTF_8));
        if (result.getInt("version") != 1 || result.getInt("rounds") != 600000) {
            throw new IllegalArgumentException();
        }
        return result;
    }

    private static byte[] open(byte[] key, String sealed, String aad) throws Exception {
        byte[] packet = Base64.decode(sealed, Base64.NO_WRAP);
        if (packet.length < 28 || key.length != 32) throw new IllegalArgumentException();
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, new SecretKeySpec(key, "AES"),
                    new GCMParameterSpec(128, packet, 0, 12));
        cipher.updateAAD(aad.getBytes(StandardCharsets.UTF_8));
        return cipher.doFinal(packet, 12, packet.length - 12);
    }

    static JSONArray unlock(byte[] data, char[] password, String biometric) throws Exception {
        byte[] key = null, wrapping = null, contents = null;
        try {
            JSONObject header = parse(data);
            String id = header.getString("id");
            if (biometric != null && header.getBoolean("biometric")) {
                key = Base64.decode(biometric, Base64.NO_WRAP);
            } else {
                byte[] salt = Base64.decode(header.getString("salt"), Base64.NO_WRAP);
                if (salt.length != 16 || password == null || password.length == 0) {
                    throw new IllegalArgumentException();
                }
                PBEKeySpec input = new PBEKeySpec(password, salt, 600000, 256);
                try {
                    wrapping = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256")
                            .generateSecret(input).getEncoded();
                } finally { input.clearPassword(); }
                key = open(wrapping, header.getString("pass"), id + "/master");
            }
            contents = open(key, header.getString("payload"), id + "/autofill-v1");
            return new JSONArray(new String(contents, StandardCharsets.UTF_8));
        } finally {
            if (password != null) Arrays.fill(password, '\0');
            if (wrapping != null) Arrays.fill(wrapping, (byte) 0);
            if (key != null) Arrays.fill(key, (byte) 0);
            if (contents != null) Arrays.fill(contents, (byte) 0);
        }
    }
}
