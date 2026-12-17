import Flutter
import Photos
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
    registerStorageChannel(engineBridge.pluginRegistry)
  }

  /// 导出：图片存系统相册，其它文件存到「文件」App 可见的 Documents/exports。
  private func registerStorageChannel(_ registry: FlutterPluginRegistry) {
    guard let registrar = registry.registrar(forPlugin: "YktStorage") else { return }
    let channel = FlutterMethodChannel(
      name: "ykt/storage",
      binaryMessenger: registrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      guard let args = call.arguments as? [String: Any],
        let typed = args["bytes"] as? FlutterStandardTypedData,
        let name = args["name"] as? String
      else {
        result(FlutterError(code: "bad_args", message: "缺少 bytes 或 name", details: nil))
        return
      }
      let data = typed.data
      switch call.method {
      case "saveImage":
        self.saveToPhotos(data: data, result: result)
      case "saveFile":
        self.saveToDocuments(data: data, name: name, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func saveToPhotos(data: Data, result: @escaping FlutterResult) {
    guard let image = UIImage(data: data) else {
      result(FlutterError(code: "bad_image", message: "图片无法解析", details: nil))
      return
    }
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async {
          result(FlutterError(code: "no_perm", message: "没有相册写入权限，请到系统设置里允许", details: nil))
        }
        return
      }
      PHPhotoLibrary.shared().performChanges({
        PHAssetChangeRequest.creationRequestForAsset(from: image)
      }) { success, error in
        DispatchQueue.main.async {
          if success {
            result("相册（照片 App）")
          } else {
            result(
              FlutterError(
                code: "save_failed",
                message: error?.localizedDescription ?? "保存到相册失败",
                details: nil
              )
            )
          }
        }
      }
    }
  }

  private func saveToDocuments(data: Data, name: String, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .utility).async {
      do {
        let docs = try FileManager.default.url(
          for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let dir = docs.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        try data.write(to: file, options: .atomic)
        DispatchQueue.main.async { result(file.path) }
      } catch {
        DispatchQueue.main.async {
          result(
            FlutterError(
              code: "save_failed",
              message: error.localizedDescription,
              details: nil
            )
          )
        }
      }
    }
  }
}
