import UserNotifications
import Flutter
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
