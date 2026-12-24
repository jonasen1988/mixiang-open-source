package org.example.mixiang;

import android.security.keystore.KeyGenParameterSpec;
import android.security.keystore.KeyProperties;
import android.util.AtomicFile;
import android.util.Base64;
import java.io.File;
import java.io.FileNotFoundException;
import java.io.FileOutputStream;
import java.io.IOException;
import java.security.GeneralSecurityException;
import java.security.KeyStore;
import java.util.Arrays;
import javax.crypto.Cipher;
import javax.crypto.KeyGenerator;
import javax.crypto.SecretKey;
import javax.crypto.spec.GCMParameterSpec;

/** Wraps only the random per-device unlock key. Vault secrets stay in Dart. */
final class PasswordlessKey {
    private static final String STORE = "AndroidKeyStore";
    private static final String ALIAS = "mixiang.passwordless.v1";
    private static final int NONCE_BYTES = 12;
    private static final int TAG_BITS = 128;

    private static AtomicFile file(File directory) {
        return new AtomicFile(new File(directory, "passwordless.v1"));
    }

    private static KeyStore store() throws GeneralSecurityException, IOException {
        KeyStore keys = KeyStore.getInstance(STORE);
        keys.load(null);
        return keys;
    }

    static void save(File directory, String encoded) throws GeneralSecurityException, IOException {
        if (encoded == null || encoded.length() != 44) throw new GeneralSecurityException();
        byte[] secret = Base64.decode(encoded, Base64.NO_WRAP);
        try {
            if (secret.length != 32) throw new GeneralSecurityException();
            KeyGenerator generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, STORE);
            generator.init(new KeyGenParameterSpec.Builder(ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT | KeyProperties.PURPOSE_DECRYPT)
                    .setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build());
            Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
            cipher.init(Cipher.ENCRYPT_MODE, generator.generateKey());
            byte[] wrapped = cipher.doFinal(secret);
            byte[] nonce = cipher.getIV();
            if (nonce.length != NONCE_BYTES) throw new GeneralSecurityException();
            AtomicFile target = file(directory);
            FileOutputStream out = target.startWrite();
            try {
                out.write(nonce);
                out.write(wrapped);
                target.finishWrite(out);
            } catch (IOException ex) {
                target.failWrite(out);
                throw ex;
            }
        } finally {
            Arrays.fill(secret, (byte) 0);
        }
    }

    static String read(File directory) throws GeneralSecurityException, IOException {
        SecretKey key = (SecretKey) store().getKey(ALIAS, null);
        if (key == null) return null;
        byte[] sealed;
        try {
            sealed = file(directory).readFully();
        } catch (FileNotFoundException ex) {
            return null;
        }
        if (sealed.length != NONCE_BYTES + 32 + TAG_BITS / 8) throw new GeneralSecurityException();
        Cipher cipher = Cipher.getInstance("AES/GCM/NoPadding");
        cipher.init(Cipher.DECRYPT_MODE, key, new GCMParameterSpec(TAG_BITS, sealed, 0, NONCE_BYTES));
        byte[] secret = cipher.doFinal(sealed, NONCE_BYTES, sealed.length - NONCE_BYTES);
        try {
            if (secret.length != 32) throw new GeneralSecurityException();
            return Base64.encodeToString(secret, Base64.NO_WRAP);
        } finally {
            Arrays.fill(secret, (byte) 0);
        }
    }

    static void clear(File directory) throws GeneralSecurityException, IOException {
        store().deleteEntry(ALIAS);
        file(directory).delete();
    }
}
