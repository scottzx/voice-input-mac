import CoreGraphics
import Foundation
import Vision

/// One text observation in Vision normalized coordinates (origin bottom-left, 0...1).
public struct OCRTextBlock: Equatable, Sendable {
    public let text: String
    public let boundingBox: CGRect

    public init(text: String, boundingBox: CGRect) {
        self.text = text
        self.boundingBox = boundingBox
    }
}

/// Offline on-device OCR powered by Apple's native Vision framework (`VNRecognizeTextRequest`).
public enum ScreenshotOCR {
    public static let preferredLanguages = ["zh-Hans", "zh-Hant", "en-US"]

    /// Recognizes text in `image` using Vision `.accurate` mode with automatic language detection
    /// and returns reading-order lines joined with `\n`.
    public static func recognizeText(
        in image: CGImage,
        languages: [String] = preferredLanguages
    ) throws -> String {
        var recognizedBlocks: [OCRTextBlock] = []
        var requestError: Error?

        let request = VNRecognizeTextRequest { req, err in
            if let err {
                requestError = err
                return
            }
            let observations = (req.results as? [VNRecognizedTextObservation]) ?? []
            recognizedBlocks = observations.compactMap { obs in
                guard let candidate = obs.topCandidates(1).first else { return nil }
                let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                return OCRTextBlock(text: text, boundingBox: obs.boundingBox)
            }
        }
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages
        if #available(macOS 13.0, *) {
            request.automaticallyDetectsLanguage = true
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])
        if let requestError {
            throw requestError
        }
        return assembleLines(from: recognizedBlocks)
    }

    /// Groups Vision text boxes (origin bottom-left) into visual top-to-bottom lines,
    /// sorting boxes on the same line left-to-right.
    public static func assembleLines(from blocks: [OCRTextBlock]) -> String {
        let nonEmpty = blocks.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !nonEmpty.isEmpty else { return "" }

        // Sort highest visual row first (larger midY = higher on screen), then left-to-right.
        let sorted = nonEmpty.sorted { lhs, rhs in
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > 0.0001 {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }

        var lines: [[OCRTextBlock]] = []
        for block in sorted {
            if var lastLine = lines.last, isSameVisualLine(lastLine, block) {
                lastLine.append(block)
                lines[lines.count - 1] = lastLine
            } else {
                lines.append([block])
            }
        }

        return lines.map { line in
            let ordered = line.sorted { $0.boundingBox.minX < $1.boundingBox.minX }
            var joined = ""
            for item in ordered {
                let piece = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !piece.isEmpty else { continue }
                if joined.isEmpty {
                    joined = piece
                } else {
                    let glue = TextCleanup.glue(previous: joined, incoming: piece)
                    joined += (glue.isEmpty ? " " : glue) + piece
                }
            }
            return joined
        }
        .filter { !$0.isEmpty }
        .joined(separator: "\n")
    }

    private static func isSameVisualLine(_ line: [OCRTextBlock], _ candidate: OCRTextBlock) -> Bool {
        guard !line.isEmpty else { return false }
        let avgMidY = line.map(\.boundingBox.midY).reduce(0, +) / CGFloat(line.count)
        let avgHeight = line.map(\.boundingBox.height).reduce(0, +) / CGFloat(line.count)
        let tolerance = max(0.005, min(avgHeight, candidate.boundingBox.height) * 0.55)
        return abs(avgMidY - candidate.boundingBox.midY) <= tolerance
    }
}
