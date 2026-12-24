package org.example.mixiang;

import android.app.PendingIntent;
import android.app.assist.AssistStructure;
import android.content.Intent;
import android.os.CancellationSignal;
import android.service.autofill.AutofillService;
import android.service.autofill.Dataset;
import android.service.autofill.FillCallback;
import android.service.autofill.FillRequest;
import android.service.autofill.FillResponse;
import android.service.autofill.SaveCallback;
import android.service.autofill.SaveRequest;
import android.text.InputType;
import android.view.View;
import android.view.autofill.AutofillId;
import android.widget.RemoteViews;
import java.util.ArrayDeque;
import java.util.List;
import android.service.autofill.FillContext;

/** The service only identifies sign-in fields. The separate authenticated
 * picker returns one explicitly selected dataset to the requesting app. */
public final class MixiangAutofillService extends AutofillService {
    static final String CLIENT = "client", DOMAIN = "domain", USER = "user", PASS = "pass";

    @Override public void onFillRequest(FillRequest request, CancellationSignal cancel, FillCallback callback) {
        FillResponse response = null;
        try {
            if (new AutofillStore(this).exists() && !cancel.isCanceled()) {
                List<FillContext> contexts = request.getFillContexts();
                if (!contexts.isEmpty()) response = response(contexts.get(contexts.size()-1).getStructure());
            }
        } catch (RuntimeException ignored) {
            // Malformed or unsupported view trees must not expose the vault.
        }
        if (!cancel.isCanceled()) callback.onSuccess(response);
    }

    @Override public void onSaveRequest(SaveRequest request, SaveCallback callback) {
        callback.onSuccess();
    }

    private FillResponse response(AssistStructure structure) {
        String client = structure.getActivityComponent().getPackageName();
        if (client.equals(getPackageName())) return null;
        for (int i = 0; i < structure.getWindowNodeCount(); i++) {
            AutofillId user = null, pass = null, focused = null;
            String domain = null;
            ArrayDeque<AssistStructure.ViewNode> stack = new ArrayDeque<>();
            stack.add(structure.getWindowNodeAt(i).getRootViewNode());
            for (int count = 0; !stack.isEmpty(); count++) {
                if (count > 5000) return null;
                AssistStructure.ViewNode node = stack.pop();
                if (node.getVisibility() != View.VISIBLE) continue;
                for (int c = node.getChildCount()-1; c >= 0; c--) stack.push(node.getChildAt(c));
                String web = node.getWebDomain();
                if (android.os.Build.VERSION.SDK_INT >= 28) {
                    String scheme = node.getWebScheme();
                    if (scheme != null && !"https".equalsIgnoreCase(scheme)) return null;
                }
                if (web != null && !web.isEmpty()) {
                    if (!web.matches("[A-Za-z0-9.-]{1,253}") ||
                        (domain != null && !domain.equalsIgnoreCase(web))) return null;
                    domain = web;
                }
                AutofillId id = node.getAutofillId();
                if (id == null || node.getAutofillType() != View.AUTOFILL_TYPE_TEXT || !node.isEnabled()) continue;
                if (node.isFocused()) focused = id;
                int type = node.getInputType() & (InputType.TYPE_MASK_CLASS | InputType.TYPE_MASK_VARIATION);
                boolean isPass = type == (InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD)
                        || type == (InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD);
                boolean isUser = type == (InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS)
                        || type == (InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS);
                String[] hints = node.getAutofillHints();
                if (hints != null) for (String hint : hints) {
                    if ("newPassword".equalsIgnoreCase(hint) || "new-password".equalsIgnoreCase(hint)) return null;
                    isPass |= "password".equalsIgnoreCase(hint) || "current-password".equalsIgnoreCase(hint);
                    isUser |= "username".equalsIgnoreCase(hint) || "emailAddress".equalsIgnoreCase(hint)
                            || "email".equalsIgnoreCase(hint);
                }
                if (isPass) {
                    if (pass != null || isUser) return null;
                    pass = id;
                } else if (isUser) {
                    if (user != null) return null;
                    user = id;
                }
            }
            if (pass == null || focused == null || (!focused.equals(user) && !focused.equals(pass))) continue;
            Intent pick = new Intent(this, AutofillPicker.class)
                    .putExtra(CLIENT, client).putExtra(DOMAIN, domain)
                    .putExtra(USER, user).putExtra(PASS, pass);
            // Only pass explicit, preselected ids. No client extras are needed.
            PendingIntent auth = PendingIntent.getActivity(this, 0, pick,
                    PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_ONE_SHOT | PendingIntent.FLAG_CANCEL_CURRENT);
            RemoteViews label = new RemoteViews(getPackageName(), android.R.layout.simple_list_item_1);
            label.setTextViewText(android.R.id.text1, "解锁秘箱并选择账户");
            Dataset.Builder dataset = new Dataset.Builder(label).setAuthentication(auth.getIntentSender());
            if (user != null) dataset.setValue(user, null);
            dataset.setValue(pass, null);
            return new FillResponse.Builder().addDataset(dataset.build()).build();
        }
        return null;
    }
}
