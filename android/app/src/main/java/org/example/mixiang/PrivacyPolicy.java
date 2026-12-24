package org.example.mixiang;

import android.accessibilityservice.AccessibilityServiceInfo;
import android.app.Activity;
import android.app.admin.DevicePolicyManager;
import android.content.ComponentName;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.os.Build;
import android.os.UserManager;
import android.view.accessibility.AccessibilityManager;
import android.view.inputmethod.InputMethodInfo;
import android.view.inputmethod.InputMethodManager;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** Never uses a parent-profile manager. All operations stay in the current user. */
final class PrivacyPolicy {
    private final Activity activity;
    private final DevicePolicyManager policy;
    private final ComponentName receiver;
    private final ComponentName admin;
    final String role;

    PrivacyPolicy(Activity activity) {
        this.activity = activity;
        policy = activity.getSystemService(DevicePolicyManager.class);
        receiver = new ComponentName(activity, PrivacyAdmin.class);
        String app = activity.getPackageName();
        if (policy != null && policy.isProfileOwnerApp(app) && policy.isAdminActive(receiver)) {
            role = "profile";
        } else if (policy != null && policy.isDeviceOwnerApp(app) && policy.isAdminActive(receiver)) {
            role = "device";
        } else if (hasPackageAccess(app)) {
            role = "delegate";
        } else {
            role = "";
        }
        admin = role.equals("delegate") ? null : receiver;
    }

    boolean authorized() {
        return !role.isEmpty();
    }

    private boolean hasPackageAccess(String app) {
        if (policy == null || Build.VERSION.SDK_INT < 26) return false;
        try {
            return policy.getDelegatedScopes(null, app)
                    .contains(DevicePolicyManager.DELEGATION_PACKAGE_ACCESS);
        } catch (SecurityException denied) {
            return false;
        }
    }

    Intent provisionIntent() {
        // UserManager.isManagedProfile() is public only from Android 11.
        // On earlier releases isProvisioningAllowed() checks the caller's user.
        if (authorized() || policy == null
                || (Build.VERSION.SDK_INT >= 30 && activity.getSystemService(UserManager.class).isManagedProfile())
                || !activity.getPackageManager().hasSystemFeature(PackageManager.FEATURE_MANAGED_USERS)
                || !policy.isProvisioningAllowed(DevicePolicyManager.ACTION_PROVISION_MANAGED_PROFILE)) {
            return null;
        }
        Intent intent = new Intent(DevicePolicyManager.ACTION_PROVISION_MANAGED_PROFILE)
                .putExtra(DevicePolicyManager.EXTRA_PROVISIONING_DEVICE_ADMIN_COMPONENT_NAME, receiver);
        ResolveInfo installer = activity.getPackageManager().resolveActivity(intent,
                PackageManager.MATCH_SYSTEM_ONLY | PackageManager.MATCH_DEFAULT_ONLY);
        if (installer == null || installer.activityInfo == null) return null;
        return intent.setClassName(installer.activityInfo.packageName, installer.activityInfo.name);
    }

    private Set<String> protectedPackages() {
        Set<String> excluded = new HashSet<>();
        excluded.add(activity.getPackageName());
        List<ComponentName> admins = policy.getActiveAdmins();
        if (admins != null) {
            for (ComponentName admin : admins) excluded.add(admin.getPackageName());
        }
        PackageManager pm = activity.getPackageManager();
        Intent home = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME);
        for (ResolveInfo item : pm.queryIntentActivities(home, 0)) {
            excluded.add(item.activityInfo.packageName);
        }
        InputMethodManager keyboards = activity.getSystemService(InputMethodManager.class);
        for (InputMethodInfo info : keyboards.getEnabledInputMethodList()) {
            excluded.add(info.getPackageName());
        }
        AccessibilityManager accessibility = activity.getSystemService(AccessibilityManager.class);
        for (AccessibilityServiceInfo info : accessibility.getEnabledAccessibilityServiceList(
                AccessibilityServiceInfo.FEEDBACK_ALL_MASK)) {
            excluded.add(info.getResolveInfo().serviceInfo.packageName);
        }
        return excluded;
    }

    // Used for both display and native revalidation immediately before applying.
    Map<String, String> candidates() {
        if (!authorized()) throw new SecurityException();
        PackageManager pm = activity.getPackageManager();
        Set<String> excluded = protectedPackages();
        Intent intent = new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER);
        Map<String, String> labels = new LinkedHashMap<>();
        for (ResolveInfo item : pm.queryIntentActivities(intent, 0)) {
            ApplicationInfo app = item.activityInfo.applicationInfo;
            if ((app.flags & (ApplicationInfo.FLAG_SYSTEM | ApplicationInfo.FLAG_UPDATED_SYSTEM_APP)) != 0
                    || !app.enabled || excluded.contains(app.packageName)
                    || policy.isApplicationHidden(admin, app.packageName)) continue;
            labels.put(app.packageName, app.loadLabel(pm).toString());
        }
        return labels;
    }

    List<Map<String, Object>> apps(Set<String> selection) {
        List<Map<String, Object>> result = new ArrayList<>();
        for (Map.Entry<String, String> entry : candidates().entrySet()) {
            Map<String, Object> app = new LinkedHashMap<>();
            app.put("package", entry.getKey());
            app.put("name", entry.getValue());
            app.put("selected", selection.contains(entry.getKey()));
            result.add(app);
        }
        return result;
    }

    boolean isHidden(String name) {
        if (!authorized() || activity.getPackageName().equals(name)) throw new SecurityException();
        return policy.isApplicationHidden(admin, name);
    }

    boolean apply(String name, boolean hidden) {
        if (!authorized() || activity.getPackageName().equals(name)) throw new SecurityException();
        return policy.setApplicationHidden(admin, name, hidden) && isHidden(name) == hidden;
    }
}
