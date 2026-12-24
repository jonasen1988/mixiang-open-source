import Foundation
import LocalAuthentication
import Security

enum VaultBiometricFailure {
    static func describe(_ error: Error?) -> (code: String, message: String) {
        let ns = error as NSError?
        let interrupted = ("biometric_interrupted", "本次验证被系统中断。请回到解锁界面重试，或输入主密码。")
        let failed = ("biometric_failed", "生物识别未通过，请重试或输入主密码。")
        let cancelled = ("cancelled", "已取消生物识别，可以使用主密码。")
        if let ns, ns.domain == LAError.errorDomain {
            switch LAError.Code(rawValue: ns.code) {
            case .authenticationFailed: return failed
            case .systemCancel, .notInteractive: return interrupted
            case .userCancel, .appCancel, .userFallback: return cancelled
            case .biometryLockout:
                #if os(macOS)
                return ("biometric_lockout", "触控 ID 已被系统锁定。请先用 Mac 登录密码解锁设备，再重试。")
                #else
                return ("biometric_lockout", "生物识别已被系统锁定。请先用 iPhone 锁屏密码解锁手机，再重试。")
                #endif
            case .biometryNotEnrolled:
                return ("biometric_not_enrolled", "设备尚未录入面容或指纹。请先在系统设置中完成录入，或输入主密码。")
            case .biometryNotAvailable:
                #if os(macOS)
                return ("biometric_unavailable", "系统当前未提供触控 ID，请检查 Mac 的触控 ID 设置，或输入主密码。")
                #else
                return ("biometric_unavailable", "系统当前未提供生物识别。使用面容 ID 的设备可在系统设置中检查秘箱的面容 ID 权限，也可输入主密码。")
                #endif
            case .passcodeNotSet:
                return ("biometric_passcode_missing", "请先设置设备解锁密码，再启用生物识别。")
            case .invalidContext:
                return ("biometric_context_expired", "本次验证会话已失效，请重新点生物识别或输入主密码。")
            default:
                return ("biometric_unavailable", "系统未能完成生物识别（LA \(ns.code)），请重试或输入主密码。")
            }
        }
        if let ns, ns.domain == NSOSStatusErrorDomain {
            switch ns.code {
            case Int(errSecItemNotFound):
                return ("biometric_key_missing", "找不到本机的生物解锁凭据。请用主密码解锁后，在设置中关闭再开启生物识别。")
            case Int(errSecInteractionNotAllowed): return interrupted
            case Int(errSecUserCanceled): return cancelled
            case Int(errSecAuthFailed): return failed
            case Int(errSecMissingEntitlement):
                return ("biometric_key_access", "此安装版本没有读取生物解锁凭据的权限。请使用主密码。")
            default:
                return ("keychain", "无法访问本机生物解锁凭据（系统代码 \(ns.code)），请使用主密码。")
            }
        }
        return ("biometric_unavailable", "本次未能完成生物识别，请重试或输入主密码。")
    }
}
