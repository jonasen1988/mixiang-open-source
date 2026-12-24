import Flutter
import Foundation
import UIKit
import WidgetKit

/// The extension receives only the expiry labels and dates it renders.
enum ExpiryWidgetBridge {
    private static let kind = "KeyfolioExpiryWidget"
    private static let writes = DispatchQueue(label: "keyfolio.widget-summary")
    private static var channel: FlutterMethodChannel?
    private static var pendingOpen = false
    private static var protectedDataObserver: NSObjectProtocol?
    private static var checkedExistingSummary = false // Access on writes only.

    // An update can launch with the vault still locked. Repair only the existing
    // projection, without opening the vault or republishing any credentials.
    private static func prepareExistingSummary() {
        writes.async {
            guard !checkedExistingSummary else { return }
            do {
                let url = try ExpirySummaryFile.url()
                let repaired = try ExpirySummaryFile.repair(at: url)
                if repaired || FileManager.default.isReadableFile(atPath: url.path) {
                    WidgetCenter.shared.reloadTimelines(ofKind: kind)
                }
                checkedExistingSummary = true
            } catch {
                // A launch before the first device unlock must retry after unlock.
            }
        }
    }

    @discardableResult
    static func open(_ url: URL) -> Bool {
        guard let host = ExpirySummaryFile.hostIdentifier, url.absoluteString == host + "://expiries" else { return false }
        pendingOpen = true
        channel?.invokeMethod("openRequested", arguments: nil)
        return true
    }

    static func register(with messenger: FlutterBinaryMessenger) {
        if protectedDataObserver == nil {
            protectedDataObserver = NotificationCenter.default.addObserver(
                forName: UIApplication.protectedDataDidBecomeAvailableNotification,
                object: nil, queue: .main
            ) { _ in prepareExistingSummary() }
        }
        if UIApplication.shared.isProtectedDataAvailable { prepareExistingSummary() }

        let link = FlutterMethodChannel(name: "vault/expiry-widget-link", binaryMessenger: messenger)
        channel = link
        link.setMethodCallHandler { call, result in
            guard call.method == "takeRequest" else { result(FlutterMethodNotImplemented); return }
            let value = pendingOpen
            pendingOpen = false
            result(value)
        }
        let data = FlutterMethodChannel(name: "vault/expiry-widget", binaryMessenger: messenger)
        data.setMethodCallHandler { call, result in
            guard call.method == "publish" || call.method == "clear" else {
                result(FlutterMethodNotImplemented)
                return
            }
            writes.async {
                do {
                    let changed = try update(call)
                    if changed { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
                    DispatchQueue.main.async { result(nil) }
                } catch {
                    DispatchQueue.main.async {
                        result(FlutterError(code: "widget_snapshot", message: "暂时无法更新到期提醒小组件。", details: nil))
                    }
                }
            }
        }
    }

    private static func update(_ call: FlutterMethodCall) throws -> Bool {
        let files = FileManager.default
        let url = try ExpirySummaryFile.url()
        if call.method == "clear" {
            guard files.fileExists(atPath: url.path) else { return false }
            try files.removeItem(at: url)
            return true
        }
        guard let args = call.arguments as? [String: Any], args["version"] as? Int == 1,
              let rows = args["items"] as? [[String: Any]] else { throw CocoaError(.fileWriteUnknown) }
        let items: [[String: Any]] = try rows.map { item in
            guard let category = item["kind"] as? String, ["account", "asset"].contains(category),
                  let title = item["title"] as? String else { throw CocoaError(.fileWriteUnknown) }
            var row: [String: Any] = ["kind": category, "title": title, "platform": item["platform"] as? String ?? ""]
            if let day = item["day"] as? String { row["day"] = day }
            else if let instant = item["at"] as? NSNumber { row["at"] = instant }
            else { throw CocoaError(.fileWriteUnknown) }
            return row
        }
        let summary = try JSONSerialization.data(withJSONObject: ["version": 1, "items": items], options: .sortedKeys)
        return try ExpirySummaryFile.save(summary, to: url)
    }
}
