import AppKit
import Vision

package enum TextRecognizer {
    /// Строки с местом на картинке: доли, начало — левый верхний угол. Без исправления по словарю: оно портит имена.
    package static func lines(_ image: CGImage) -> [(text: String, box: CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["ru-RU", "uk-UA", "en-US"]
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { line in
            let b = line.boundingBox
            return line.topCandidates(1).first.map { ($0.string, CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)) }
        }
    }

    package static func recognize(_ image: CGImage) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["ru-RU", "uk-UA", "en-US"]
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch {
            return ""
        }
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
