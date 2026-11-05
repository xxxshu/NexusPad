import Flutter
import UIKit
import QuartzCore

private final class DisplayRefreshPlugin: NSObject, FlutterPlugin {
  private var displayLink: CADisplayLink?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.nexuspad.display",
      binaryMessenger: registrar.messenger()
    )
    let instance = DisplayRefreshPlugin()
    registrar.addMethodCallDelegate(instance, channel: channel)
    instance.requestHighestRefreshRate()
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "requestHighestRefreshRate" else {
      result(FlutterMethodNotImplemented)
      return
    }
    requestHighestRefreshRate()
    result([
      "maximumFramesPerSecond": UIScreen.main.maximumFramesPerSecond,
    ])
  }

  private func requestHighestRefreshRate() {
    let maximum = UIScreen.main.maximumFramesPerSecond
    guard maximum > 0 else { return }

    let displayLink = displayLink ?? CADisplayLink(
      target: self,
      selector: #selector(displayLinkDidFire)
    )
    if self.displayLink == nil {
      displayLink.add(to: .main, forMode: .common)
      self.displayLink = displayLink
    }
    if #available(iOS 15.0, *) {
      let rate = Float(maximum)
      displayLink.preferredFrameRateRange = CAFrameRateRange(
        minimum: rate,
        maximum: rate,
        preferred: rate
      )
    } else {
      displayLink.preferredFramesPerSecond = maximum
    }
  }

  @objc private func displayLinkDidFire(_ displayLink: CADisplayLink) {}
}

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
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "NativeGamepadInputPlugin"
    ) {
      NativeGamepadInputPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "DisplayRefreshPlugin"
    ) {
      DisplayRefreshPlugin.register(with: registrar)
    }
  }
}
