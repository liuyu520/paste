import Foundation
import Vision

/// One worker serializes Vision requests. No network service or clipboard access.
public actor ImageTextRecognizer {
    public init() {}

    public func recognize(_ data: Data) async throws -> String {
        try Task.checkCancellation()
        guard data.count <= ClipboardReader.maximumBytes else { throw AnnotationError.tooLarge }
        let image = try ImageAnnotationRenderer.image(from: data)
        let work = TextRecognitionRequest()
        work.request.recognitionLevel = .accurate
        work.request.usesLanguageCorrection = false
        let supported = try work.request.supportedRecognitionLanguages()
        let languages = ["zh-Hans", "en-US"].filter { supported.contains($0) }
        if !languages.isEmpty { work.request.recognitionLanguages = languages }
        return try await withTaskCancellationHandler {
            do { try VNImageRequestHandler(cgImage: image, options: [:]).perform([work.request]) }
            catch { if Task.isCancelled { throw CancellationError() }; throw error }
            try Task.checkCancellation()
            return (work.request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
        } onCancel: { work.request.cancel() }
    }
}

// A request has one performer; Vision's cancellation API may run concurrently.
private final class TextRecognitionRequest: @unchecked Sendable {
    let request = VNRecognizeTextRequest()
}
