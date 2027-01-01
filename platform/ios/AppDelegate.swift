import CFNetwork
import Flutter
import ImageIO
import UIKit

@main
@objc class AppDelegate:
  FlutterAppDelegate,
  FlutterImplicitEngineDelegate,
  UIDocumentPickerDelegate,
  UIAdaptivePresentationControllerDelegate
{
  private var exportResult: FlutterResult?

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    let channel = FlutterMethodChannel(
      name: "easy_copy/ios", binaryMessenger: engineBridge.applicationRegistrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "capabilities":
        result([
          "isIPad": UIDevice.current.userInterfaceIdiom == .pad,
          "avif": (CGImageSourceCopyTypeIdentifiers() as NSArray).contains("public.avif"),
        ])
      case "exportArchive":
        guard let path = call.arguments as? String else {
          result(FlutterError(code: "archive", message: "缺少导出文件", details: nil))
          return
        }
        self?.exportArchive(URL(fileURLWithPath: path), result: result)
      case "systemProxy":
        guard let address = call.arguments as? String, let url = URL(string: address) else {
          result(FlutterError(code: "url", message: "无效的网络地址", details: nil))
          return
        }
        DispatchQueue.global(qos: .utility).async {
          let proxy = Self.proxyForURL(url)
          DispatchQueue.main.async { result(proxy) }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  // Ask CFNetwork for this destination so Wi-Fi exceptions apply to images and DoH too.
  nonisolated private static func proxyForURL(_ url: URL) -> Any? {
    guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() else { return nil }
    let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as NSArray
    guard let proxy = proxies.firstObject as? [String: Any],
      let type = proxy[kCFProxyTypeKey as String] as? String,
      type != kCFProxyTypeNone as String
    else { return nil }

    let scheme: String
    if type == (kCFProxyTypeHTTP as String) || type == (kCFProxyTypeHTTPS as String) {
      // An HTTP proxy uses CONNECT for HTTPS destinations.
      scheme = "http"
    } else if type == (kCFProxyTypeSOCKS as String) {
      scheme = "socks5h"
    } else {
      return FlutterError(code: "proxy", message: "请改用手动代理", details: nil)
    }
    guard let host = proxy[kCFProxyHostNameKey as String] as? String,
      let port = proxy[kCFProxyPortNumberKey as String] as? Int
    else { return FlutterError(code: "proxy", message: "系统代理地址无效", details: nil) }
    let address = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
    // CFNetwork supplies unescaped credentials only when they are available.
    var components = URLComponents()
    components.scheme = scheme
    components.host = address
    components.port = port
    components.user = proxy[kCFProxyUsernameKey as String] as? String
    components.password = proxy[kCFProxyPasswordKey as String] as? String
    guard let proxyURL = components.string else {
      return FlutterError(code: "proxy", message: "系统代理地址无效", details: nil)
    }
    return proxyURL
  }

  private func exportArchive(_ url: URL, result: @escaping FlutterResult) {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    guard exportResult == nil,
      let presenter = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController,
      presenter.presentedViewController == nil
    else {
      result(FlutterError(code: "archive", message: "暂时无法打开文件选择器", details: nil))
      return
    }
    let picker: UIDocumentPickerViewController
    if #available(iOS 14.0, *) {
      picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    } else {
      picker = UIDocumentPickerViewController(url: url, in: .exportToService)
    }
    exportResult = result
    picker.delegate = self
    picker.presentationController?.delegate = self
    presenter.present(picker, animated: true)
  }

  private func finishExport(_ exported: Bool) {
    guard let result = exportResult else { return }
    exportResult = nil
    result(exported)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    finishExport(!urls.isEmpty)
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishExport(false)
  }

  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    finishExport(false)
  }
}
