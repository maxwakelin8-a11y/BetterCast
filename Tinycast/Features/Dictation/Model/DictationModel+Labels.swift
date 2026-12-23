import DictationCore
import Foundation

extension DictationModel {
    var title: String {
        switch self {
        case .cohere: "Cohere Transcribe 2"
        case .cohereNano: "Cohere Transcribe 2 Nano"
        }
    }

    var summary: String {
        switch self {
        case .cohere: String(localized: "Most accurate. Takes about half a second for a paragraph.")
        case .cohereNano: String(localized: "Smaller and about twice as fast, with a few more mistakes.")
        }
    }
}
