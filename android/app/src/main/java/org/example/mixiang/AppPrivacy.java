package org.example.mixiang;

import android.app.Activity;
import android.content.Intent;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;

/** Menu and package policy operations run serially and require an unlocked foreground session. */
final class AppPrivacy implements MethodChannel.MethodCallHandler {
    private final Activity activity;
    private final ExecutorService io;
    private volatile int session;
    private volatile int visibleSession = -1;
    private String vault;

    AppPrivacy(Activity activity, ExecutorService io) {
        this.activity = activity;
        this.io = io;
    }

    void background() {
        vault = null;
        session++;
    }

    @Override
    public void onMethodCall(MethodCall call, MethodChannel.Result result) {
        if ("concealMenu".equals(call.method) || "dismiss".equals(call.method)) {
            session++;
            result.success(null);
            return;
        }
        if ("menuState".equals(call.method)) {
            String id = call.arguments();
            if (id == null || id.isEmpty()) {
                background();
                result.success(null);
                return;
            }
            if (!id.equals(vault)) session++;
            vault = id;
        }
        int current = session;
        String id = vault;
        if ("androidProvision".equals(call.method)) {
            try {
                if (id == null || visibleSession != current || !activity.hasWindowFocus()) {
                    throw new SecurityException();
                }
                Intent intent = new PrivacyPolicy(activity).provisionIntent();
                if (intent == null) throw new IllegalStateException();
                activity.startActivityForResult(intent, 0x4D80);
                result.success(null);
            } catch (RuntimeException failure) {
                result.error("privacy_setup", "此设备当前无法创建工作资料，请检查系统设置。", null);
            }
            return;
        }
        io.execute(() -> {
            try {
                if (id == null) throw new Denied("请先在前台解锁保险箱。");
                PrivacySettings settings = new PrivacySettings(activity.getNoBackupFilesDir());
                Object reply = handle(call, settings, current, id);
                requireCurrent(current);
                result.success(reply);
            } catch (Denied error) {
                result.error("privacy", error.getMessage(), null);
            } catch (SecurityException error) {
                result.error("privacy_policy", "当前资料的管理授权已失效，请联系管理员。", null);
            } catch (Exception error) {
                result.error("privacy", "无法完成操作，请刷新状态并检查本机存储及管理授权。", null);
            }
        });
    }

    private static final class Denied extends Exception {
        Denied(String message) { super(message); }
    }

    private void requireCurrent(int current) throws Denied {
        if (current != session) throw new Denied("请重新打开应用隐藏。");
    }

    private Object handle(MethodCall call, PrivacySettings settings, int current, String id)
            throws Exception {
        requireCurrent(current);
        if ("menuState".equals(call.method)) {
            if (id.equals(settings.remembered) && settings.length() > 0) visibleSession = current;
            Map<String, Object> state = new HashMap<>();
            state.put("visible", visibleSession == current);
            state.put("needsSetup", settings.length() == 0);
            if (settings.length() > 0) state.put("customLength", settings.length());
            return state;
        }
        if ("revealMenu".equals(call.method)) {
            if (!settings.accepts(call.arguments())) return false;
            requireCurrent(current);
            visibleSession = current;
            return true;
        }
        boolean setup = "setupMenuPassword".equals(call.method);
        if (!setup && visibleSession != current) throw new Denied("请先输入开启密码。");
        if (setup || "changeMenuPassword".equals(call.method)) {
            if (setup && settings.length() > 0) throw new Denied("本机已设置开启密码。");
            if (!setup && !settings.accepts(call.argument("current"))) {
                throw new Denied("当前开启密码不正确。");
            }
            String next = call.argument("next");
            if (!PrivacySettings.valid(next)) throw new Denied("请输入有效的开启密码。");
            settings.update(next);
            requireCurrent(current);
            settings.save();
            visibleSession = current;
            return true;
        }
        PrivacyPolicy policy = new PrivacyPolicy(activity);
        requireCurrent(current);
        switch (call.method) {
            case "status":
                break;
            case "setMenuAutoHide":
                settings.remembered = Boolean.FALSE.equals(call.arguments()) ? id : "";
                settings.save();
                break;
            case "enable":
                if (!policy.authorized()) throw new SecurityException();
                settings.enabled = true;
                settings.save();
                break;
            case "androidApps":
            case "androidSelect":
                if (!settings.enabled || !settings.hidden.isEmpty()) {
                    throw new Denied("请先恢复已隐藏的应用。");
                }
                if ("androidApps".equals(call.method)) return policy.apps(settings.selected);
                List<String> selected = call.arguments();
                if (!policy.candidates().keySet().containsAll(selected)) {
                    throw new Denied("可选应用已变化，请重新选择。");
                }
                requireCurrent(current);
                settings.selected.clear();
                settings.selected.addAll(selected);
                settings.save();
                break;
            case "hide":
                if (!settings.enabled || !settings.hidden.isEmpty() || settings.selected.isEmpty()
                        || !policy.candidates().keySet().containsAll(settings.selected)) {
                    throw new Denied("请重新确认要隐藏的应用。");
                }
                for (String name : settings.selected) {
                    requireCurrent(current);
                    if (policy.isHidden(name)) throw new Denied("应用状态已变化，请刷新后重试。");
                    // Journal before the system call, so a crash never loses a restore target.
                    settings.hidden.add(name);
                    settings.save();
                    requireCurrent(current);
                    if (!policy.apply(name, true)) {
                        if (!policy.isHidden(name)) {
                            settings.hidden.remove(name);
                            settings.save();
                        }
                        throw new Denied("系统未允许隐藏全部应用。可先恢复已隐藏的应用。");
                    }
                }
                break;
            case "show":
            case "disable":
                // Only undo changes recorded by this installation. Never enumerate
                // or unhide other packages that the administrator has restricted.
                for (String name : new ArrayList<>(settings.hidden)) {
                    requireCurrent(current);
                    if (!policy.isHidden(name) || policy.apply(name, false)) {
                        settings.hidden.remove(name);
                        settings.save();
                    }
                }
                if (!settings.hidden.isEmpty()) throw new Denied("部分应用尚未恢复，请重试或联系管理员。");
                if ("disable".equals(call.method)) {
                    settings.enabled = false;
                    settings.selected.clear();
                    settings.save();
                }
                break;
            default:
                throw new Denied("不支持此操作。");
        }
        Map<String, Object> value = new HashMap<>();
        value.put("supported", true);
        value.put("android", true);
        value.put("role", policy.role);
        value.put("canProvision", policy.provisionIntent() != null);
        value.put("enabled", settings.enabled);
        value.put("authorized", policy.authorized());
        value.put("hidden", !settings.hidden.isEmpty());
        value.put("count", settings.hidden.isEmpty() ? settings.selected.size() : settings.hidden.size());
        value.put("autoHide", !id.equals(settings.remembered));
        return value;
    }
}
