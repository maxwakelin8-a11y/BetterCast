import Foundation

public enum DictationModel: String, CaseIterable, Identifiable, Codable, Sendable {
    case cohere = "cohere-transcribe-2"
    case cohereNano = "cohere-transcribe-2-nano"

    public var id: Self { self }
    public var folderName: String { rawValue }
    public var approximateInstalledMegabytes: Int { self == .cohere ? 1405 : 335 }
    public var weights: String {
        switch self {
        case .cohere: "cohere-transcribe-2.0-Q4_K_M.gguf"
        case .cohereNano: "cohere-transcribe-2.0-nano-Q4_K_M.gguf"
        }
    }
    public var requiredFiles: Set<String> { [weights] }
    public var repository: String {
        switch self {
        case .cohere: "handy-computer/cohere-transcribe-2.0-gguf"
        case .cohereNano: "handy-computer/cohere-transcribe-2.0-nano-gguf"
        }
    }
    public var revision: String {
        switch self {
        case .cohere: "c5ee570b152bafdede71a08da15a10526d889209"
        case .cohereNano: "e964315c3683c5c767418452ccce0819f455ac11"
        }
    }
}
