import Foundation
import MeshKit

/// MeshKit's `FailureExplainer` speaks for its demo app: British spelling, and advice naming the demo's screens. Its
/// one hook, `crewSetupAdvice`, takes festy's "not set up for your crew" line; everything else (and `explain(report:)`
/// and `bluetoothProblem`, which have no hook) is rewritten here in festy's words (US English, festy's Mesh sheet and
/// its buttons) with the same meaning. Text it doesn't know passes through unchanged, so a newer MeshKit line still
/// shows, just in the demo's words. Every `FailureExplainer` explanation in `App/Mesh/` goes through here.
enum MeshWording {
    static func festy(_ e: Explanation) -> Explanation {
        Explanation(title: phrases(e.title), detail: phrases(e.detail),
                    advice: e.advice.compactMap { line in adviceLines[line] ?? phrases(line) })
    }

    /// The <time> of "last seen <time>", for a position older than MeshKit's `lastSeenAfterMs` (rule 15): "14:05", or
    /// with its date when it is not from today.
    static func lastSeenTime(atMs ms: Int64) -> String {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        let day: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(date) ? .omitted : .abbreviated
        return date.formatted(date: day, time: .shortened)
    }

    /// The advice line of the two `notConfiguredForCrew` errors, through MeshKit's hook.
    static let crewSetupAdvice = "Set the node up in the Mesh sheet: Check node, then Apply"

    /// MeshKit's wording (no festy-only errors to word, so no `appExplanation`), then the rewrite for the detail texts
    /// and the other advice lines that still use the demo's words.
    static func explain(_ error: Error) -> Explanation {
        festy(FailureExplainer.explain(error, appExplanation: nil, crewSetupAdvice: crewSetupAdvice))
    }

    static func explain(report: NodeConfigReport) -> Explanation? { FailureExplainer.explain(report: report).map(festy) }

    static func bluetoothProblem(_ state: BLECentralState) -> Explanation? { FailureExplainer.bluetoothProblem(state).map(festy) }

    /// Whole advice lines that name the demo's screens; nil drops a line the rewrite made redundant.
    private static let adviceLines: [String: String?] = [
        "Configure the node for your crew again": "Set the node up again in the Mesh sheet: Check node, then Apply",
        "Configure the node for your crew again to switch the extra channel off":
            "Set the node up again in the Mesh sheet (Check node, then Apply) to switch the extra channel off",
        "Configure the node again": "Run Check node again, then Apply",
        "Connect to your node and try again": "Wait for the Mesh sheet to show Connected, then try again",
        "Wait for the status to read connected, then try again": "Wait for the Mesh sheet to show Connected, then try again",
        "Wait for the status to read connected": "Wait for the Mesh sheet to show Connected",
        "Wait a minute for the node to restart, then check it again": "Wait a minute for the node to restart, then tap Check node again",
        "Wait for the node to restart, then check it again": "Wait for the node to restart, then tap Check node again",
        "Then check the node again": "Then tap Check node again",
        "Then set the node up again": "Then set the node up again in the Mesh sheet",
        // Festy has no "Restart the node and set it up" button: a power-cycle by hand is the way, so the second line repeats it.
        "Use \"Restart the node and set it up\" below: the app restarts the node first":
            "Power-cycle the node (switch it off and on), then tap Try again and Check node",
        "Or power-cycle the node (switch it off and on) yourself first": nil,
        "Join the crew again and set the node PIN again": "Leave and join the crew again, then save the node's Bluetooth PIN again",
        "Choose a six-digit PIN": "Save or generate a six-digit PIN under Set up this node",
        "Choose another six-digit PIN": "Save another six-digit PIN, or tap Generate",
        "Scan the crew QR code again": "Tap Scan QR and scan the crew key again",
        "Ask for a new invite": "Ask a friend in the crew to tap Show QR again",
        "Scan again and pick it from the list": "Pick it from the list in the Mesh sheet and tap Pair",
        "Update the app": "Update Festy",
        "Write the message again": "Send the message again",
    ]

    /// Phrases anywhere in a title, detail or advice line, in order.
    private static let phraseTable: [(String, String)] = [
        ("a few metres", "a few feet"),
        ("Cancelled", "Canceled"),
        ("cancelled", "canceled"),
        (": join the crew to configure it.", "."),
        ("crew invite", "crew key"),
        ("This invite needs a newer app", "This crew key needs a newer version of Festy"),
        ("The invite uses a newer version than this app knows.", "The crew key uses a newer version than this version of Festy knows."),
        ("The invite is damaged", "The crew key is damaged"),
        ("The invite's key does not check out.", "The crew key does not check out."),
        ("Saved data is from a newer app", "Saved data is from a newer version of Festy"),
    ]

    private static func phrases(_ text: String) -> String {
        phraseTable.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }
}
