import Flutter
import UIKit
import CarPlay

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene, let app = UIApplication.shared.delegate as? AppDelegate else { return }
    let view = FlutterViewController(engine: app.engine, nibName: nil, bundle: nil)
    let main = UIWindow(windowScene: scene)
    main.rootViewController = view
    window = main
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    main.makeKeyAndVisible()
  }
}

final class CarScene: UIResponder, CPTemplateApplicationSceneDelegate {
  private var controller: CPInterfaceController?
  private var app: AppDelegate? { UIApplication.shared.delegate as? AppDelegate }

  func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                didConnect interfaceController: CPInterfaceController) {
    controller = interfaceController
    interfaceController.setRootTemplate(list("音乐", path: ""), animated: false, completion: nil)
  }
  func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                didDisconnectInterfaceController interfaceController: CPInterfaceController) {
    controller = nil
  }

  private func list(_ title: String, path: String) -> CPListTemplate {
    let page = CPListTemplate(title: title, sections: [])
    page.emptyViewTitleVariants = ["正在加载"]
    reload(page, path: path)
    return page
  }
  private func reload(_ page: CPListTemplate, path: String) {
    app?.invoke("list", args: ["path":path]) { [weak self, weak page] result in
      guard let self, let page else { return }
      let online = result as? [[String:Any]] ?? []
      let refresh = CPListItem(text: result is FlutterError ? "连接失败，重试" : "刷新", detailText:nil)
      refresh.handler = { [weak self, weak page] _, finish in
        if let page {self?.reload(page,path:path)}
        finish()
      }
      let limit = CPListTemplate.maximumItemCount - 1
      let remote = self.items(online, path: path, limit: limit)
      page.updateSections([CPListSection(items: remote + [refresh])])
      guard path.isEmpty || result is FlutterError else { return }
      self.app?.invoke("list", args: ["path":"cache"]) { [weak self, weak page] cached in
        guard let self, let page, let rows = cached as? [[String:Any]], !rows.isEmpty else { return }
        let offline = self.items(rows, path: "cache", limit: online.isEmpty ? limit : limit / 2)
        let visible = Array(remote.prefix(limit - offline.count))
        page.updateSections([
          CPListSection(items: visible + [refresh]),
          CPListSection(items: offline, header: "可离线播放", sectionIndexTitle: nil)
        ])
      }
    }
  }

  private func items(_ rows: [[String:Any]], path: String, limit: Int) -> [CPListItem] {
    var items: [CPListItem] = []
    for row in rows.prefix(limit) {
      guard let title = row["title"] as? String, let url = row["url"] as? String else {continue}
      let folder = row["folder"] as? Bool ?? false
      let item = CPListItem(text:title, detailText:row["artist"] as? String,
                            image:UIImage(systemName:folder ? "folder" : "music.note"))
      item.handler = { [weak self] _, finish in
        guard let self, let app = self.app else {finish(); return}
        if folder {
          self.controller?.pushTemplate(self.list(title, path:url), animated:true, completion:nil)
          finish()
        } else {
          app.invoke("select", args:["path":path,"url":url]) { [weak self] ok in
            if ok as? Bool == true {
              self?.controller?.pushTemplate(CPNowPlayingTemplate.shared, animated:true, completion:nil)
            }
            finish()
          }
        }
      }
      items.append(item)
    }
    return items
  }
}
