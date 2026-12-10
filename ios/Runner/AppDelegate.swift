import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var externalArchivePlugin: ExternalArchiveScenePlugin?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "ExternalArchiveScenePlugin") {
      let plugin = ExternalArchiveScenePlugin(registrar: registrar)
      registrar.addSceneDelegate(plugin)
      registrar.addApplicationDelegate(plugin)
      externalArchivePlugin = plugin
    }
  }
}

/// Receives external archive URLs under both UIScene (FlutterSceneDelegate)
/// and legacy UIApplicationDelegate lifecycles, copying security-scoped files
/// off the main thread.
private final class ExternalArchiveScenePlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private let channel: FlutterMethodChannel
  private var pendingExternalArchive: [String: String]?
  private var dartReady = false

  private let supportedArchiveExtensions: Set<String> = [
    "zip", "cbz", "rar", "cbr", "7z", "cb7", "tar", "cbt",
  ]

  static func register(with registrar: FlutterPluginRegistrar) {
    // Registered explicitly from AppDelegate.didInitializeImplicitFlutterEngine.
  }

  init(registrar: FlutterPluginRegistrar) {
    channel = FlutterMethodChannel(
      name: "top.jtmonster.jhentai.external.archive",
      binaryMessenger: registrar.messenger()
    )
    super.init()

    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      if call.method == "getInitialArchive" {
        self.dartReady = true
        let payload = self.pendingExternalArchive
        self.pendingExternalArchive = nil
        result(payload)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    DispatchQueue.global(qos: .utility).async {
      self.cleanupStaleExternalArchiveCache()
    }
  }

  // MARK: - FlutterSceneLifeCycleDelegate (UIScene cold & warm start)

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let urlContexts = connectionOptions?.urlContexts else {
      return false
    }
    for context in urlContexts {
      if acceptAndCopyArchiveURL(context.url) {
        return true
      }
    }
    return false
  }

  func scene(_ scene: UIScene, openURLContexts urlContexts: Set<UIOpenURLContext>) -> Bool {
    for context in urlContexts {
      if acceptAndCopyArchiveURL(context.url) {
        return true
      }
    }
    return false
  }

  // MARK: - FlutterApplicationLifeCycleDelegate fallback

  func application(
    _ application: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    return acceptAndCopyArchiveURL(url)
  }

  private func acceptAndCopyArchiveURL(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    let ext = url.pathExtension.lowercased()
    guard supportedArchiveExtensions.contains(ext) else { return false }

    let accessed = url.startAccessingSecurityScopedResource()
    let standardizedPath = url.standardizedFileURL.path
    let title = url.deletingPathExtension().lastPathComponent
    let fileName = "\(Int(Date().timeIntervalSince1970 * 1000))_\(url.lastPathComponent)"

    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      defer {
        if accessed {
          url.stopAccessingSecurityScopedResource()
        }
      }
      guard let self = self else { return }

      let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("external_archives", isDirectory: true)
      try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

      let destURL = tempDir.appendingPathComponent(fileName)
      do {
        if FileManager.default.fileExists(atPath: destURL.path) {
          try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: url, to: destURL)
      } catch {
        return
      }

      let payload: [String: String] = [
        "path": destURL.path,
        "title": title,
        "sourceKey": standardizedPath,
      ]
      DispatchQueue.main.async {
        if self.dartReady {
          self.channel.invokeMethod("openArchive", arguments: payload)
        } else {
          self.pendingExternalArchive = payload
        }
      }
    }
    return true
  }

  private func cleanupStaleExternalArchiveCache() {
    let tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("external_archives", isDirectory: true)
    guard let files = try? FileManager.default.contentsOfDirectory(
      at: tempDir,
      includingPropertiesForKeys: [.contentModificationDateKey]
    ) else {
      return
    }
    let cutoff = Date().addingTimeInterval(-24 * 60 * 60)
    for file in files {
      if let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
         let modified = values.contentModificationDate,
         modified < cutoff {
        try? FileManager.default.removeItem(at: file)
      }
    }
  }
}
