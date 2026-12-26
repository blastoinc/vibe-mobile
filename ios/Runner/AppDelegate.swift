import UserNotifications
import Flutter
import Security
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let messenger = engineBridge.pluginRegistry.registrar(forPlugin: "VibeBadge")!.messenger()
    CarVoice.shared.register(messenger)
    FlutterMethodChannel(name: "dev.blasto.vibe_app/timezone", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "iana" else {
          result(FlutterMethodNotImplemented)
          return
        }
        result(TimeZone.current.identifier)
      }
    FlutterMethodChannel(name: "dev.blasto.vibe_app/accounts", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        switch call.method {
        case "read":
          result(BlastoAccountsKeychain.read())
        case "write":
          guard let json = call.arguments as? String else {
            result(FlutterError(code: "bad_args", message: "Expected JSON", details: nil))
            return
          }
          BlastoAccountsKeychain.write(json)
          result(nil)
        case "peers":
          result([String]())
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    FlutterMethodChannel(name: "dev.blasto.vibe_app/badges", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "setBadgeCount", let count = call.arguments as? Int else {
          result(FlutterMethodNotImplemented)
          return
        }
        if #available(iOS 16.0, *) {
          UNUserNotificationCenter.current().setBadgeCount(count)
        } else {
          UIApplication.shared.applicationIconBadgeNumber = count
        }
        result(nil)
      }
  }
}

enum BlastoAccountsKeychain {
  static let group = "4A65AJT797.dev.blasto.shared"
  static let service = "dev.blasto.shared.accounts"
  static let account = "blasto_accounts_v1"

  static func query() -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrAccessGroup as String: group,
    ]
  }

  static func read() -> String? {
    var item: CFTypeRef?
    var lookup = query()
    lookup[kSecReturnData as String] = true
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    let status = SecItemCopyMatching(lookup as CFDictionary, &item)
    guard status == errSecSuccess, let data = item as? Data else { return nil }
    return String(data: data, encoding: .utf8)
  }

  static func write(_ json: String) {
    let data = Data(json.utf8)
    let status = SecItemUpdate(query() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if status == errSecItemNotFound {
      var add = query()
      add[kSecValueData as String] = data
      add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
      SecItemAdd(add as CFDictionary, nil)
    }
  }
}
