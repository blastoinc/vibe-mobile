#if canImport(AppIntents)
import AppIntents
import Foundation

@available(iOS 16.0, *)
@MainActor private func askVibe(_ id: String, idea: String? = nil) async -> IntentDialog {
    let answer: String = await withCheckedContinuation { continuation in
        CarVoice.shared.command(id, source: "siri", idea: idea) {
            continuation.resume(returning: $0)
        }
    }
    return "\(answer)"
}

@available(iOS 16.0, *)
struct CaptureIdea: AppIntent {
    static var title: LocalizedStringResource = "Capture idea"
    @Parameter(title: "Idea", requestValueDialog: "What is your app idea?")
    var idea: String
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await askVibe("capture", idea: idea))
    }
}

@available(iOS 16.0, *)
struct ProjectStatus: AppIntent {
    static var title: LocalizedStringResource = "Check status"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await askVibe("status"))
    }
}

@available(iOS 16.0, *)
struct NextQuestion: AppIntent {
    static var title: LocalizedStringResource = "Next question"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await askVibe("question"))
    }
}

@available(iOS 16.0, *)
struct WorksheetSummary: AppIntent {
    static var title: LocalizedStringResource = "Worksheet summary"
    func perform() async throws -> some IntentResult & ProvidesDialog {
        .result(dialog: await askVibe("summary"))
    }
}

@available(iOS 16.0, *)
struct BlastoShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CaptureIdea(), phrases: ["Capture idea in \(.applicationName)"],
                    shortTitle: "Capture idea", systemImageName: "mic")
        AppShortcut(intent: ProjectStatus(), phrases: ["Check \(.applicationName) status"],
                    shortTitle: "Check status", systemImageName: "checkmark.circle")
        AppShortcut(intent: NextQuestion(), phrases: ["Read next question in \(.applicationName)"],
                    shortTitle: "Next question", systemImageName: "questionmark.circle")
        AppShortcut(intent: WorksheetSummary(), phrases: ["Read worksheet summary in \(.applicationName)"],
                    shortTitle: "Worksheet summary", systemImageName: "doc.text")
    }
}
#endif
