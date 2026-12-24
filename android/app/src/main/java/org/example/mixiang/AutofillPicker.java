package org.example.mixiang;

import android.app.AlertDialog;
import android.content.Intent;
import android.os.Bundle;
import android.service.autofill.Dataset;
import android.text.InputType;
import android.text.TextUtils;
import android.view.View;
import android.view.WindowManager;
import android.view.autofill.AutofillId;
import android.view.autofill.AutofillManager;
import android.view.autofill.AutofillValue;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.RemoteViews;
import androidx.fragment.app.FragmentActivity;
import org.json.JSONArray;
import org.json.JSONObject;
import java.util.Arrays;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Private, one-use authentication Activity for Android's Autofill framework. */
public final class AutofillPicker extends FragmentActivity {
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private AutofillStore store;
    private BiometricKey biometrics;
    private byte[] snapshot;
    private AutofillId user, pass;
    private LinearLayout list;
    private String client, domain;
    private boolean closed;
    private AlertDialog confirm;
    private final Runnable timeout = this::finish;

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
        setResult(RESULT_CANCELED);
        Intent request = getIntent();
        client = request.getStringExtra(MixiangAutofillService.CLIENT);
        domain = request.getStringExtra(MixiangAutofillService.DOMAIN);
        user = request.getParcelableExtra(MixiangAutofillService.USER);
        pass = request.getParcelableExtra(MixiangAutofillService.PASS);
        if (client == null || pass == null || state != null) { finish(); return; }
        store = new AutofillStore(this);
        biometrics = new BiometricKey(this);
        ScrollView scroller = new ScrollView(this);
        scroller.setImportantForAutofill(View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS);
        list = new LinearLayout(this);
        list.setOrientation(LinearLayout.VERTICAL);
        int pad = (int) (24 * getResources().getDisplayMetrics().density);
        list.setPadding(pad,pad,pad,pad);
        list.setFitsSystemWindows(true);
        scroller.addView(list);
        setContentView(scroller);
        list.postDelayed(timeout, 120000);
        io.execute(() -> {
            try {
                snapshot = store.read();
                boolean canUseBio = AutofillStore.parse(snapshot).getBoolean("biometric");
                runOnUiThread(() -> login(canUseBio));
            } catch (Exception ex) { runOnUiThread(this::finish); }
        });
    }

    private String target() {
        return "请求应用包名  " + client + (domain == null ? "" : "\n页面声明的域名  " + domain);
    }
    private TextView text(String value, int size) {
        TextView view = new TextView(this);
        view.setText(value);
        view.setTextSize(size);
        view.setPadding(0, 12, 0, 12);
        list.addView(view);
        return view;
    }
    private Button button(String title, View.OnClickListener action) {
        Button view = new Button(this);
        view.setAllCaps(false);
        view.setText(title);
        view.setOnClickListener(action);
        list.addView(view);
        return view;
    }
    private void login(boolean useBio) {
        if (closed || isFinishing()) return;
        list.removeAllViews();
        text("解锁秘箱", 24);
        text(target(), 15);
        EditText field = new EditText(this);
        field.setHint("主密码");
        field.setSaveEnabled(false);
        field.setSingleLine();
        field.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        field.setImeOptions(android.view.inputmethod.EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING);
        list.addView(field);
        button("解锁", v -> {
            char[] password = new char[field.length()];
            TextUtils.getChars(field.getText(), 0, field.length(), password, 0);
            field.getText().clear();
            load(password, null);
        });
        if (useBio && biometrics.available()) {
            button("使用生物识别", v -> biometrics.authenticate(null, (value, ok) -> {
                if (!closed && ok) load(null, value);
            }));
        }
        button("取消", v -> finish());
    }
    private void load(char[] password, String secret) {
        list.removeAllViews();
        text("正在验证…", 17);
        final byte[] current = snapshot;
        io.execute(() -> {
            try {
                JSONArray entries = AutofillStore.unlock(current, password, secret);
                runOnUiThread(() -> showAccounts(entries));
            } catch (Exception ex) {
                runOnUiThread(() -> {
                    if (closed) return;
                    login(false);
                    text("解锁失败。请检查主密码，或返回秘箱更新自动填充。", 15);
                });
            }
        });
    }

    private void showAccounts(JSONArray accounts) {
        if (closed || isFinishing()) return;
        list.removeAllViews();
        text("选择要填写的账户", 22);
        text(target(), 15);
        text("应用签名及其与网站的关联未经验证。请确认这是你信任的应用和登录页面。", 15);
        button("取消", v -> finish());
        int matches = 0;
        for (int i = 0; i < accounts.length(); i++) {
            JSONObject item = accounts.optJSONObject(i);
            if (item == null) continue;
            String site = item.optString("host");
            String host = android.net.Uri.parse(site.contains("://") ? site : "https://" + site).getHost();
            if (host == null || (domain != null && !domain.equalsIgnoreCase(host))) continue;
            String label = host + " · " + item.optString("username");
            button(label, v -> {
                confirm = new AlertDialog.Builder(this)
                        .setTitle("确认填写到该应用？")
                        .setMessage(target() + "\n\n" + label +
                            "\n\n应用签名及其与网站的关联未经验证。确认后应用可获得所选账户的密码。")
                        .setNegativeButton("取消", null)
                        .setPositiveButton("确认填写", (dialog, which) -> deliver(item)).create();
                confirm.getWindow().addFlags(WindowManager.LayoutParams.FLAG_SECURE);
                confirm.show();
            });
            matches++;
        }
        if (matches == 0) text("没有匹配的账户，请先在秘箱中填写正确的登录网址。", 16);
    }

    private void deliver(JSONObject item) {
        io.execute(() -> {
            try {
                // Do not submit a password deleted or edited during the prompt.
                if (!Arrays.equals(snapshot, store.read())) { runOnUiThread(this::finish); return; }
                runOnUiThread(() -> {
                    if (closed || isFinishing()) return;
                    RemoteViews label = new RemoteViews(getPackageName(), android.R.layout.simple_list_item_1);
                    label.setTextViewText(android.R.id.text1, "秘箱");
                    Dataset.Builder output = new Dataset.Builder(label);
                    if (user != null) output.setValue(user, AutofillValue.forText(item.optString("username")));
                    output.setValue(pass, AutofillValue.forText(item.optString("password")));
                    Intent data = new Intent().putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT, output.build());
                    if (android.os.Build.VERSION.SDK_INT >= 31) {
                        data.putExtra(AutofillManager.EXTRA_AUTHENTICATION_RESULT_EPHEMERAL_DATASET, true);
                    }
                    setResult(RESULT_OK, data);
                    finish();
                });
            } catch (Exception ex) { runOnUiThread(this::finish); }
        });
    }

    @Override protected void onStop() {
        closed = true;
        if (confirm != null) confirm.dismiss();
        if (list != null) {
            list.removeCallbacks(timeout);
            list.removeAllViews();
        }
        if (biometrics != null) biometrics.cancel();
        io.shutdownNow();
        finish();
        super.onStop();
    }
}
