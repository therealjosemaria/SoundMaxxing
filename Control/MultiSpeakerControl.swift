import AppIntents
import SwiftUI
import WidgetKit

/// A "Multi-Speaker Play" switch for Control Center and the menu bar (macOS 26 and later).
/// It talks to the SoundMaxxing menu bar app through its local API, so the app must be running.
@main
struct SoundMaxxingControls: WidgetBundle {
    var body: some Widget {
        MultiSpeakerToggle()
    }
}

struct MultiSpeakerToggle: ControlWidget {
    static let kind = "io.github.therealjosemaria.SoundMaxxing.multi-speaker-toggle"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: MultiSpeakerValue()) { isOn in
            ControlWidgetToggle("Multi-Speaker Play", isOn: isOn, action: SetMultiSpeakerPlay()) { on in
                Label(on ? "On" : "Off", systemImage: on ? "hifispeaker.2.fill" : "hifispeaker.2")
            }
        }
        .displayName("Multi-Speaker Play")
        .description("Play your Mac's sound on all the speakers ticked in SoundMaxxing, in sync.")
    }
}

struct MultiSpeakerValue: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        (try? await SoundMaxxingApp.call("/api/status"))?["active"] as? Bool ?? false
    }
}

struct SetMultiSpeakerPlay: SetValueIntent {
    static let title: LocalizedStringResource = "Multi-Speaker Play"

    @Parameter(title: "On")
    var value: Bool

    func perform() async throws -> some IntentResult {
        let reply = try await SoundMaxxingApp.call(value ? "/api/on" : "/api/off")
        if let error = reply["error"] as? String, !error.isEmpty { throw SoundMaxxingError.refused(error) }
        return .result()
    }
}

enum SoundMaxxingError: Error, CustomLocalizedStringResourceConvertible {
    case notRunning
    case refused(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notRunning: return "Open the SoundMaxxing app first."
        case .refused(let reason): return "\(reason)"
        }
    }
}

enum SoundMaxxingApp {
    static func call(_ path: String) async throws -> [String: Any] {
        guard let url = URL(string: "http://127.0.0.1:8770\(path)") else { throw SoundMaxxingError.notRunning }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("1", forHTTPHeaderField: "X-SoundMaxxing")
        do {
            let (data, _) = try await URLSession.shared.data(for: request)
            return (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        } catch {
            throw SoundMaxxingError.notRunning
        }
    }
}
