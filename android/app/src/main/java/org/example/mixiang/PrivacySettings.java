package org.example.mixiang;

import android.os.Build;
import android.util.AtomicFile;
import android.util.Base64;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.Arrays;
import java.util.LinkedHashSet;
import java.util.Set;
import javax.crypto.SecretKeyFactory;
import javax.crypto.spec.PBEKeySpec;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Device-local menu verifier and recovery list. Never enters the synced vault. */
final class PrivacySettings {
    private final AtomicFile file;
    private final JSONObject data;
    final Set<String> selected = new LinkedHashSet<>();
    final Set<String> hidden = new LinkedHashSet<>();
    boolean enabled;
    String remembered;

    PrivacySettings(File directory) throws IOException, JSONException {
        file = new AtomicFile(new File(directory, "app-privacy-v1.json"));
        JSONObject stored;
        try {
            stored = new JSONObject(new String(file.readFully(), StandardCharsets.UTF_8));
        } catch (FileNotFoundException missing) {
            stored = new JSONObject();
        }
        data = stored;
        enabled = data.optBoolean("enabled");
        remembered = data.optString("remembered", "");
        load("selected", selected);
        load("hidden", hidden);
    }

    private void load(String name, Set<String> items) throws JSONException {
        if (!data.has(name)) return;
        JSONArray values = data.getJSONArray(name);
        for (int i = 0; i < values.length(); i++) items.add(values.getString(i));
    }

    void save() throws IOException, JSONException {
        data.put("enabled", enabled);
        data.put("remembered", remembered);
        data.put("selected", new JSONArray(selected));
        data.put("hidden", new JSONArray(hidden));
        FileOutputStream stream = file.startWrite();
        try {
            stream.write(data.toString().getBytes(StandardCharsets.UTF_8));
            file.finishWrite(stream);
        } catch (IOException error) {
            file.failWrite(stream);
            throw error;
        }
    }

    int length() {
        return data.optInt("length", 0);
    }

    boolean accepts(String candidate) throws GeneralSecurityException, JSONException {
        if (candidate == null || !valid(candidate) || candidate.length() != length()) return false;
        byte[] value = derive(candidate);
        try {
            return MessageDigest.isEqual(value, Base64.decode(data.getString("hash"), Base64.NO_WRAP));
        } finally {
            Arrays.fill(value, (byte) 0);
        }
    }

    static boolean valid(String password) {
        if (password == null || password.trim().isEmpty() || "/privacy".equals(password)) return false;
        for (int i = 0; i < password.length(); i++) {
            char c = password.charAt(i);
            if (c < 32 || c > 126) return false;
        }
        return true;
    }

    void update(String next) throws GeneralSecurityException, JSONException {
        byte[] salt = new byte[16];
        new SecureRandom().nextBytes(salt);
        data.put("salt", Base64.encodeToString(salt, Base64.NO_WRAP));
        data.put("length", next.length());
        data.put("legacy", Build.VERSION.SDK_INT < 26);
        byte[] value = derive(next);
        try {
            data.put("hash", Base64.encodeToString(value, Base64.NO_WRAP));
        } finally {
            Arrays.fill(value, (byte) 0);
        }
    }

    private byte[] derive(String value) throws GeneralSecurityException, JSONException {
        // Android 7 lacks the PBKDF2WithHmacSHA256 provider. Keep existing
        // verifiers readable after an OS upgrade and upgrade on password change.
        boolean legacy = data.getBoolean("legacy");
        SecretKeyFactory factory = SecretKeyFactory.getInstance(
                legacy ? "PBKDF2WithHmacSHA1" : "PBKDF2WithHmacSHA256");
        char[] input = value.toCharArray();
        PBEKeySpec spec = new PBEKeySpec(input, Base64.decode(data.getString("salt"), Base64.NO_WRAP),
                legacy ? 1300000 : 600000, legacy ? 160 : 256);
        Arrays.fill(input, (char) 0);
        try {
            return factory.generateSecret(spec).getEncoded();
        } finally {
            spec.clearPassword();
        }
    }
}
