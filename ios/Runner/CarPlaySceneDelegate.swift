#if canImport(CarPlay)
import CarPlay

final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var revision = 0
    private weak var controller: CPInterfaceController?

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didConnect interfaceController: CPInterfaceController) {
        controller = interfaceController
        render(nil)
        CarVoice.shared.changed = { [weak self] data in self?.render(data) }
        CarVoice.shared.load()
    }

    func templateApplicationScene(_ scene: CPTemplateApplicationScene,
                                  didDisconnectInterfaceController interfaceController: CPInterfaceController) {
        revision += 1
        CarVoice.shared.changed = nil
        controller = nil
    }

    private func render(_ data: [String: Any]?, reply: String? = nil) {
        revision += 1
        var rows = [CPListItem]()
        if let items = data?["items"] as? [[String: String]], let prompt = data?["listen"] as? String {
            for item in [["id": "listen", "title": prompt]] + items {
                guard let id = item["id"], let title = item["title"] else { continue }
                let row = CPListItem(text: title, detailText: nil)
                row.handler = { [weak self] _, complete in
                    complete()
                    self?.execute(id, title: title, data: data)
                }
                rows.append(row)
            }
        } else {
            rows.append(CPListItem(text: NSLocalizedString("Open Blasto Vibe when parked.", comment: ""),
                                   detailText: nil))
        }
        let list = CPListTemplate(title: reply ?? "Blasto Vibe", sections: [CPListSection(items: rows)])
        controller?.setRootTemplate(list, animated: false, completion: nil)
    }

    private func execute(_ id: String, title: String, data: [String: Any]?) {
        let current = revision
        let state = CPVoiceControlState(identifier: "voice", titleVariants: [title],
                                        image: nil, repeats: false)
        let voice = CPVoiceControlTemplate(voiceControlStates: [state])
        controller?.presentTemplate(voice, animated: true) { [weak self] shown, _ in
            guard self?.revision == current else { return }
            if shown { voice.activateVoiceControlState(withIdentifier: "voice") }
            CarVoice.shared.command(id, source: "carPlay") { response in
                guard self?.revision == current else { return }
                if shown { self?.controller?.dismissTemplate(animated: false, completion: nil) }
                self?.render(data, reply: response)
            }
        }
    }
}
#endif
