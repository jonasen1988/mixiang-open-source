package org.example.mixiang;

import android.app.admin.DeviceAdminReceiver;
import android.app.admin.DevicePolicyManager;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.os.UserManager;

/** Android sends this to the new profile after the user approves provisioning. */
public final class PrivacyAdmin extends DeviceAdminReceiver {
    @Override
    public void onProfileProvisioningComplete(Context context, Intent intent) {
        DevicePolicyManager policy = context.getSystemService(DevicePolicyManager.class);
        if (policy != null && context.getSystemService(UserManager.class).isManagedProfile()
                && policy.isProfileOwnerApp(context.getPackageName())) {
            policy.setProfileEnabled(new ComponentName(context, PrivacyAdmin.class));
        }
    }
}
