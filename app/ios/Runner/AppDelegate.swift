import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // The library can be restored from the server and belongs to this installation.
    do {
      let manager = FileManager.default
      var library = try manager.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      ).appendingPathComponent("KuraLibrary", isDirectory: true)
      try manager.createDirectory(at: library, withIntermediateDirectories: true)
      try manager.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
        ofItemAtPath: library.path
      )
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try library.setResourceValues(values)
    } catch {
      return false
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "kura/storage", binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, reply in
      do {
        let manager = FileManager.default
        if call.method == "free" {
          let attributes = try manager.attributesOfFileSystem(forPath: NSHomeDirectory())
          reply(attributes[.systemFreeSize])
        } else if call.method == "protect", let path = call.arguments as? String {
          try manager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: path
          )
          reply(nil)
        } else {
          reply(FlutterMethodNotImplemented)
        }
      } catch {
        reply(FlutterError(code: "storage", message: nil, details: nil))
      }
    }
  }
}
