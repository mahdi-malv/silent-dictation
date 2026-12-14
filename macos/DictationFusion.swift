import Foundation

enum DictationFusion {
    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{M}\p{N}]+(?:['’.-][\p{L}\p{M}\p{N}]+)*"#)
    private static let uncertainWordProbability = 0.5

    static func combine(audio: RecognitionResult, visual: RecognitionResult) -> RecognitionResult {
        let audioText = audio.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let visualText = visual.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !audioText.isEmpty else {
            return RecognitionResult(text: visualText, error: visual.error ?? audio.error)
        }

        let audioRanges = wordRanges(in: audioText)
        let visualRanges = wordRanges(in: visualText)
        guard let scoredWords = audio.words, audioRanges.count >= 3,
              audioRanges.count == visualRanges.count, scoredWords.count == audioRanges.count else {
            return audio
        }

        let audioWords = audioRanges.map { normalized(audioText[$0]) }
        let visualWords = visualRanges.map { normalized(visualText[$0]) }
        let differences = audioWords.indices.filter { audioWords[$0] != visualWords[$0] }

        // Require agreement on every other word before making a substitution.
        guard differences.count == 1, let index = differences.first,
              scoredWords[index].probability < uncertainWordProbability else { return audio }
        let scoredText = scoredWords[index].text
        let scoredRanges = wordRanges(in: scoredText)
        guard scoredRanges.count == 1, let scoredRange = scoredRanges.first,
              normalized(scoredText[scoredRange]) == audioWords[index] else { return audio }

        var text = audioText
        var replacement = String(visualText[visualRanges[index]])
        if audioText[audioRanges[index]].first?.isUppercase == true {
            replacement = replacement.prefix(1).uppercased() + replacement.dropFirst()
        }
        text.replaceSubrange(audioRanges[index], with: replacement)
        return RecognitionResult(text: text)
    }

    private static func wordRanges(in text: String) -> [Range<String.Index>] {
        wordPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text)
        }
    }

    private static func normalized(_ word: Substring) -> String {
        word.lowercased().replacingOccurrences(of: "’", with: "'")
    }
}
