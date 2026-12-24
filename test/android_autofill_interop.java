package org.example.mixiang;

import java.nio.charset.StandardCharsets;
import java.util.Arrays;
import org.json.JSONArray;
import org.json.JSONObject;

/** Exercised by the sibling Dart test. Calls the app's actual AutofillStore.unlock(). */
final class AndroidAutofillInterop {
    public static void main(String[] args) throws Exception {
        JSONObject input = new JSONObject(new String(System.in.readAllBytes(), StandardCharsets.UTF_8));
        byte[] passwordOnly = input.getString("passwordOnly").getBytes(StandardCharsets.UTF_8);
        byte[] enabled = input.getString("biometricEnabled").getBytes(StandardCharsets.UTF_8);
        String key = input.getString("deviceKey");
        JSONObject expected = input.getJSONObject("expected");
        char[] password = input.getString("master").toCharArray();
        verify(AutofillStore.unlock(passwordOnly, password, null), expected);
        if (!Arrays.equals(password, new char[password.length])) throw new AssertionError("password retained");
        verify(AutofillStore.unlock(enabled, input.getString("master").toCharArray(), null), expected);
        verify(AutofillStore.unlock(enabled, null, key), expected);
        try {
            AutofillStore.unlock(passwordOnly, null, key);
            throw new AssertionError("biometric disabled but accepted");
        } catch (IllegalArgumentException expectedFailure) {
            // A snapshot without biometric consent must require the master password.
        }
        System.out.println("autofill interop OK");
    }

    private static void verify(JSONArray entries, JSONObject expected) throws Exception {
        if (entries.length() != 1) throw new AssertionError("account count");
        JSONObject actual = entries.getJSONObject(0);
        if (actual.getString("id").isEmpty() || actual.length() != expected.length() + 1) {
            throw new AssertionError("unexpected fields");
        }
        for (String field : new String[]{"host", "username", "password", "label"}) {
            if (!actual.getString(field).equals(expected.getString(field))) {
                throw new AssertionError("field mismatch: " + field);
            }
        }
    }
}
