package org.example.mixiang;

import android.app.admin.DeviceAdminReceiver;
import android.app.admin.DevicePolicyManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;

/** Android sends this to the new profile after the user approves provisioning. */
public final class PrivacyAdmin extends DeviceAdminReceiver {
    @Override
    public void onProfileProvisioningComplete(Context context, Intent intent) {
        DevicePolicyManager policy = context.getSystemService(DevicePolicyManager.class);
        ComponentName admin = new ComponentName(context, PrivacyAdmin.class);
        // The owner-specific profile check is public from API 24.
        if (policy != null && policy.isProfileOwnerApp(context.getPackageName())
                && policy.isAdminActive(admin) && policy.isManagedProfile(admin)) {
            policy.setProfileEnabled(admin);
        }
    }
}
