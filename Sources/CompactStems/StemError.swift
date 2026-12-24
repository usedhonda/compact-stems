import Foundation

public enum StemError: LocalizedError {
    case unreadable(String)
    case unsupportedAudio(String)
    case emptyAudio
    case outputExists(String)
    case unexpectedModel
    case invalidRequest(String)
    case processing(String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path): return "Cannot read \(path) as audio. Check that it exists and is an audio file."
        case .unsupportedAudio(let found):
            return "Input must be 44.1 kHz stereo (found \(found)). Convert it first: ffmpeg -i INPUT -ar 44100 -ac 2 OUTPUT.wav"
        case .emptyAudio: return "The input contains no audio."
        case .outputExists(let path): return "Refusing to overwrite \(path)"
        case .unexpectedModel: return "The model does not have the expected inputs and outputs. Use the model from the matching release."
        case .invalidRequest(let reason): return reason
        case .processing(let reason): return reason
        }
    }
}
