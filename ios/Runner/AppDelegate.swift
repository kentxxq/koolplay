import Flutter
import UIKit
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  let engine = FlutterEngine(name: "KoolPlay", project: nil, allowHeadlessExecution: true)
  private var channel: FlutterMethodChannel!
  private var ready = false
  private var pending: [() -> Void] = []

  override func application(_ application: UIApplication,
      didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
    engine.run()
    GeneratedPluginRegistrant.register(with: engine)
    channel = FlutterMethodChannel(name: "koolplay/system", binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      switch call.method {
      case "ready":
        self.ready = true
        let jobs = self.pending
        self.pending.removeAll()
        jobs.forEach { $0() }
      case "state":
        if let state = call.arguments as? [String: Any],
           let defaults = UserDefaults(suiteName: playbackGroup) {
          for key in ["title", "artist", "playing"] { defaults.set(state[key], forKey: key) }
          let path = state["cover"] as? String ?? ""
          if let image = UIImage(contentsOfFile: path) {
            let preview = UIGraphicsImageRenderer(size: CGSize(width: 140,height: 140)).image { _ in
              image.draw(in: CGRect(x: 0,y: 0,width: 140,height: 140))
            }
            defaults.set(preview.jpegData(compressionQuality: 0.85), forKey: "cover")
          } else { defaults.removeObject(forKey: "cover") }
          WidgetCenter.shared.reloadTimelines(ofKind: "KoolPlayWidget")
        }
      default: result(FlutterMethodNotImplemented); return
      }
      result(nil)
    }
    if #available(iOS 17.0, *) {
      PlaybackIntent.send = { [weak self] action in
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
          guard let self else { continuation.resume(); return }
          self.invoke(action) { _ in continuation.resume() }
        }
      }
    }
    return super.application(application,didFinishLaunchingWithOptions: options)
  }

  func invoke(_ method: String, args: Any? = nil, done: FlutterResult? = nil) {
    let job: () -> Void = { [weak self] in self?.channel.invokeMethod(method, arguments: args, result: done) }
    if ready { job() } else { pending.append(job) }
  }
}
