import Foundation

/// The language the paper itself is printed in.
///
/// Not the same thing as `FeedbackLanguage`, which is what the teacher reads.
/// A paper can be set in Traditional Chinese and fed back in English; the
/// marking prompt needs to know the first, the teacher's notes the second.
///
/// This exists because the pipeline guessed. `LocalOCRService` carried
/// `["en-US", "zh-Hant"]` for every paper, and the prompt described one kind
/// of exam — method marks, answer marks, units — which is a physics paper, not
/// a Chinese language paper where Section A is four options and Section B is
/// 得分點. A Chinese paper that the app is told about reads correctly on the
/// first pass instead of being discovered halfway through a class.
enum PaperLanguage: String, Codable, CaseIterable, Identifiable {
    case english = "en"
    case traditionalChinese = "zh-Hant"
    case simplifiedChinese = "zh-Hans"

    var id: String { rawValue }

    /// What the picker shows.
    var title: String {
        switch self {
        case .english: "English"
        case .traditionalChinese: "繁體中文"
        case .simplifiedChinese: "简体中文"
        }
    }

    /// What the prompt calls it. "Traditional Chinese" is clearer to a model
    /// than a BCP-47 tag, and the native name removes the ambiguity between
    /// the two scripts.
    var promptName: String {
        switch self {
        case .english: "English"
        case .traditionalChinese: "Traditional Chinese (繁體中文)"
        case .simplifiedChinese: "Simplified Chinese (简体中文)"
        }
    }

    var isChinese: Bool { self != .english }

    /// Scripts the on-device recogniser should try, most likely first.
    ///
    /// Vision mixes a fallback Roman script into the Chinese passes so a
    /// Chinese paper with English instructions, a student's English working,
    /// or a Latin question letter still reads. Traditional is the fallback for
    /// an English paper because every paper this app has been used on carries
    /// Chinese names and `zh-Hant` never hurt the English reads — it is the
    /// existing behaviour, kept.
    ///
    /// The two Chinese scripts are never requested together: Vision treats
    /// them as competing models for the same characters and answering with
    /// both is how a 繁體 paper comes back 简体.
    var ocrLanguages: [String] {
        switch self {
        case .english: ["en-US", "zh-Hant"]
        case .traditionalChinese: ["zh-Hant", "en-US"]
        case .simplifiedChinese: ["zh-Hans", "en-US"]
        }
    }

    /// The feedback language a Chinese paper should default to, when the
    /// teacher has not said otherwise. English papers keep the existing
    /// default rather than pinning a language the profile may already set.
    var defaultFeedbackLanguage: FeedbackLanguage {
        switch self {
        case .english: .english
        case .traditionalChinese: .traditionalChinese
        case .simplifiedChinese: .simplifiedChinese
        }
    }
}
