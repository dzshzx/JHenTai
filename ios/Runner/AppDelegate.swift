import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var externalArchiveChannel: FlutterMethodChannel?
  private var pendingExternalArchive: [String: String]?

  private let supportedArchiveExtensions: Set<String> = [
    "zip", "cbz", "rar", "cbr", "7z", "cb7", "tar", "cbt",
  ]

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    cleanupExternalArchiveCache()
    if let url = launchOptions?[.url] as? URL {
      _ = handleIncomingArchiveURL(url)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let channel = FlutterMethodChannel(
      name: "top.jtmonster.jhentai.external.archive",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "getInitialArchive" {
        let payload = self?.pendingExternalArchive
        self?.pendingExternalArchive = nil
        result(payload)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
    externalArchiveChannel = channel
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if handleIncomingArchiveURL(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  private func handleIncomingArchiveURL(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    let ext = url.pathExtension.lowercased()
    guard supportedArchiveExtensions.contains(ext) else { return false }

    let accessed = url.startAccessingSecurityScopedResource()
    defer {
      if accessed {
        url.stopAccessingSecurityScopedResource()
      }
    }

    let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("external_archives", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let fileName = "\(Int(Date().timeIntervalSince1970 * 1000))_\(url.lastPathComponent)"
    let destURL = tempDir.appendingPathComponent(fileName)
    do {
      if FileManager.default.fileExists(atPath: destURL.path) {
        try FileManager.default.removeItem(at: destURL)
      }
      try FileManager.default.copyItem(at: url, to: destURL)
    } catch {
      return false
    }

    let title = url.deletingPathExtension().lastPathComponent
    let payload: [String: String] = [
      "path": destURL.path,
      "title": title,
      "sourceKey": url.lastPathComponent,
    ]
    if let channel = externalArchiveChannel {
      channel.invokeMethod("openArchive", arguments: payload)
    } else {
      pendingExternalArchive = payload
    }
    return true
  }

  private func cleanupExternalArchiveCache() {
    let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("external_archives", isDirectory: true)
    try? FileManager.default.removeItem(at: tempDir)
  }
}
