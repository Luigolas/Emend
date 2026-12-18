import Foundation
import SwiftUI

/// How the user wants their writing to sound: one of the built-in tones or one the user made.
/// Stored as its id string, so settings saved before custom tones existed still load.
struct Tone: Hashable, Codable, Identifiable {
    let id: String

    init(id: String) { self.id = id }
    init(from decoder: Decoder) throws { id = try decoder.singleValueContainer().decode(String.self) }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(id)
    }

    static let natural = Tone(id: "natural")
    static let casual = Tone(id: "casual")
    static let professional = Tone(id: "professional")
    static let friendly = Tone(id: "friendly")
    static let confident = Tone(id: "confident")
    static let academic = Tone(id: "academic")
    static let concise = Tone(id: "concise")

    static let builtIns: [Tone] = [.natural, .casual, .professional, .friendly, .confident, .academic, .concise]
    /// Built-in tones followed by the user's own.
    static var allCases: [Tone] { builtIns + ToneRegistry.custom.map { Tone(id: $0.id) } }

    var custom: CustomTone? { ToneRegistry.custom.first { $0.id == id } }
    var isCustom: Bool { id.hasPrefix("custom-") }
    /// False for a custom tone that was deleted.
    var exists: Bool { !isCustom || custom != nil }

    var label: String {
        switch id {
        case "natural": "Natural"
        case "casual": "Casual"
        case "professional": "Professional"
        case "friendly": "Friendly"
        case "confident": "Confident"
        case "academic": "Academic"
        case "concise": "Concise"
        default: custom?.name ?? "Natural"
        }
    }

    var symbol: String {
        switch id {
        case "natural": "leaf"
        case "casual": "cup.and.saucer"
        case "professional": "briefcase"
        case "friendly": "face.smiling"
        case "confident": "bolt"
        case "academic": "graduationcap"
        case "concise": "scissors"
        default: custom?.symbol ?? "leaf"
        }
    }

    var guidance: String {
        switch id {
        case "natural": "Keep the writer's own voice. Only fix what is wrong or unclear."
        case "casual": "Relaxed and conversational, like a message to a coworker you know well. Contractions are fine."
        case "professional": "Clear, polite and businesslike. No slang. Suitable for clients and managers."
        case "friendly": "Warm, positive and approachable, without being over the top."
        case "confident": "Direct and assured. Remove hedging like 'I think', 'just', 'maybe' where it weakens the message."
        case "academic": "Formal, precise and objective. Avoid contractions and casual phrasing."
        case "concise": "As short as possible while keeping the meaning. Cut filler words."
        default: custom.map { $0.guidance.isEmpty ? "Sound \($0.name.lowercased())." : $0.guidance } ?? Tone.natural.guidance
        }
    }
}

/// A tone the user defined: a name, an icon and a description of how it should sound.
struct CustomTone: Codable, Identifiable, Equatable {
    var id = "custom-" + UUID().uuidString
    var name: String
    var guidance: String
    var symbol: String = "paintbrush"

    static let symbols = ["paintbrush", "heart", "star", "flame", "sparkles", "megaphone", "hand.wave", "lightbulb",
                          "person.2", "crown", "theatermasks", "music.note", "wand.and.stars", "globe", "book", "pencil.and.scribble"]
}

/// Custom tones, readable from anywhere (kept in sync by AppSettings).
enum ToneRegistry {
    nonisolated(unsafe) static var custom: [CustomTone] = []
}

/// How many suggestions to show.
enum Strictness: String, CaseIterable, Codable, Identifiable {
    case relaxed, standard, picky
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var detail: String {
        switch self {
        case .relaxed: "Only clear mistakes"
        case .standard: "Mistakes and unclear sentences"
        case .picky: "Also style, word choice and punctuation"
        }
    }
    var guidance: String {
        switch self {
        case .relaxed: "Only flag definite spelling and grammar errors. Never flag style or word choice. Do not suggest sentence rewrites unless the sentence is broken."
        case .standard: "Flag spelling and grammar errors, and suggest a rewrite for sentences that are confusing, awkward or hard to read."
        case .picky: "Flag spelling and grammar errors, punctuation, weak or repeated word choice, passive voice and wordiness, and suggest rewrites for sentences that could be clearly better."
        }
    }
}

struct WritingLanguage: Hashable, Identifiable {
    let code: String        // BCP-47, sent to the AI
    let name: String
    let spellCode: String   // NSSpellChecker language; empty when macOS has no dictionary for it
    var id: String { code }

    /// True when macOS can spell-check this language.
    var hasDictionary: Bool { !spellCode.isEmpty && NSSpellChecker.shared.availableLanguages.contains(spellCode) }
    /// Written without spaces between words (Chinese, Japanese, Thai): changes are found character by character.
    var isSpaceless: Bool { ["zh", "yu", "ja", "th"].contains(String(code.prefix(2))) }

    static let all: [WritingLanguage] = [
        .init(code: "en-US", name: "English (US)", spellCode: "en"),
        .init(code: "en-GB", name: "English (UK)", spellCode: "en_GB"),
        .init(code: "en-AU", name: "English (Australia)", spellCode: "en_AU"),
        .init(code: "en-CA", name: "English (Canada)", spellCode: "en_CA"),
        .init(code: "en-IN", name: "English (India)", spellCode: "en_IN"),
        .init(code: "en-NZ", name: "English (New Zealand)", spellCode: "en_NZ"),
        .init(code: "en-ZA", name: "English (South Africa)", spellCode: "en_ZA"),
        .init(code: "en-SG", name: "English (Singapore)", spellCode: "en_SG"),
        .init(code: "en-IE", name: "English (Ireland)", spellCode: "en_GB"),
        .init(code: "es", name: "Spanish (Spain)", spellCode: "es"),
        .init(code: "es-MX", name: "Spanish (Mexico)", spellCode: "es"),
        .init(code: "es-AR", name: "Spanish (Argentina)", spellCode: "es"),
        .init(code: "es-CO", name: "Spanish (Colombia)", spellCode: "es"),
        .init(code: "es-US", name: "Spanish (United States)", spellCode: "es"),
        .init(code: "fr", name: "French (France)", spellCode: "fr"),
        .init(code: "fr-CA", name: "French (Canada)", spellCode: "fr"),
        .init(code: "fr-CH", name: "French (Switzerland)", spellCode: "fr"),
        .init(code: "fr-BE", name: "French (Belgium)", spellCode: "fr"),
        .init(code: "de", name: "German (Germany)", spellCode: "de"),
        .init(code: "de-AT", name: "German (Austria)", spellCode: "de"),
        .init(code: "de-CH", name: "German (Switzerland)", spellCode: "de"),
        .init(code: "it", name: "Italian (Italy)", spellCode: "it"),
        .init(code: "it-CH", name: "Italian (Switzerland)", spellCode: "it"),
        .init(code: "pt-BR", name: "Portuguese (Brazil)", spellCode: "pt_BR"),
        .init(code: "pt-PT", name: "Portuguese (Portugal)", spellCode: "pt_PT"),
        .init(code: "nl", name: "Dutch", spellCode: "nl"),
        .init(code: "sv", name: "Swedish", spellCode: "sv"),
        .init(code: "da", name: "Danish", spellCode: "da"),
        .init(code: "nb", name: "Norwegian (Bokmål)", spellCode: "nb"),
        .init(code: "nn", name: "Norwegian (Nynorsk)", spellCode: "nn"),
        .init(code: "fi", name: "Finnish", spellCode: "fi"),
        .init(code: "is", name: "Icelandic", spellCode: "is"),
        .init(code: "ga", name: "Irish", spellCode: "ga"),
        .init(code: "pl", name: "Polish", spellCode: "pl"),
        .init(code: "cs", name: "Czech", spellCode: "cs"),
        .init(code: "sk", name: "Slovak", spellCode: ""),
        .init(code: "hu", name: "Hungarian", spellCode: "hu"),
        .init(code: "ro", name: "Romanian", spellCode: "ro"),
        .init(code: "bg", name: "Bulgarian", spellCode: "bg"),
        .init(code: "hr", name: "Croatian", spellCode: ""),
        .init(code: "sl", name: "Slovenian", spellCode: "sl"),
        .init(code: "lt", name: "Lithuanian", spellCode: "lt"),
        .init(code: "el", name: "Greek", spellCode: "el"),
        .init(code: "ru", name: "Russian", spellCode: "ru"),
        .init(code: "uk", name: "Ukrainian", spellCode: "uk"),
        .init(code: "tr", name: "Turkish", spellCode: "tr"),
        .init(code: "ar", name: "Arabic", spellCode: "ar"),
        .init(code: "he", name: "Hebrew", spellCode: "he"),
        .init(code: "hi", name: "Hindi", spellCode: "hi"),
        .init(code: "pa", name: "Punjabi", spellCode: "pa"),
        .init(code: "te", name: "Telugu", spellCode: "te"),
        .init(code: "id", name: "Indonesian", spellCode: "id"),
        .init(code: "ms", name: "Malay", spellCode: ""),
        .init(code: "vi", name: "Vietnamese", spellCode: "vi"),
        .init(code: "th", name: "Thai", spellCode: ""),
        .init(code: "zh-Hans", name: "Chinese (Simplified)", spellCode: ""),
        .init(code: "zh-Hant", name: "Chinese (Traditional)", spellCode: ""),
        .init(code: "zh-TW", name: "Chinese (Taiwan)", spellCode: ""),
        .init(code: "zh-HK", name: "Chinese (Hong Kong)", spellCode: ""),
        .init(code: "yue", name: "Cantonese", spellCode: ""),
        .init(code: "ja", name: "Japanese", spellCode: ""),
        .init(code: "ko", name: "Korean", spellCode: "ko"),
        .init(code: "ca", name: "Catalan", spellCode: ""),
    ]

    static func find(_ code: String) -> WritingLanguage { all.first { $0.code == code } ?? all[0] }
}

enum IssueKind: String, Codable, CaseIterable, Identifiable {
    case spelling, grammar, punctuation, capitalization, clarity, tone

    var id: String { rawValue }

    var label: String {
        switch self {
        case .spelling: "Spelling"
        case .grammar: "Grammar"
        case .punctuation: "Punctuation"
        case .capitalization: "Capitalization"
        case .clarity: "Wording"
        case .tone: "Tone"
        }
    }

    var symbol: String {
        switch self {
        case .spelling: "textformat.abc"
        case .grammar: "text.badge.checkmark"
        case .punctuation: "ellipsis.curlybraces"
        case .capitalization: "textformat.size"
        case .clarity: "text.line.first.and.arrowtriangle.forward"
        case .tone: "theatermasks"
        }
    }

    /// Plain description, for settings.
    var detail: String {
        switch self {
        case .spelling: "Misspelled words"
        case .grammar: "Agreement, tense, articles and word forms"
        case .punctuation: "Missing full stops, question marks and commas"
        case .capitalization: "Capital letters at the start of sentences and for names"
        case .clarity: "Phrases a native speaker would put differently"
        case .tone: "Sentences that don't fit your tone"
        }
    }

    var color: NSColor {
        switch self {
        case .spelling, .grammar, .punctuation, .capitalization: Theme.red
        case .clarity: Theme.blue
        case .tone: Theme.purple
        }
    }

    /// Mistakes get a wavy line; wording (blue, a phrase) and tone (purple, a whole sentence) a straight or dashed
    /// one. These two are offers, not corrections: taken one at a time, and never part of "fix all".
    var isSentenceLevel: Bool { self == .clarity || self == .tone }
}

/// One suggestion, located in the text of the field being checked (UTF-16 range).
struct Issue: Identifiable, Equatable {
    var range: NSRange
    var kind: IssueKind
    var original: String
    var replacement: String
    var explanation: String
    /// A few words of the text around the issue, for showing the change in context.
    var before = ""
    var after = ""

    var id: String { "\(range.location):\(range.length):\(kind.rawValue):\(replacement)" }

    /// Key used to remember that the user dismissed this suggestion.
    var dismissKey: String { "\(original.lowercased())→\(replacement.lowercased())" }
}

enum Theme {
    static let red = NSColor(srgbRed: 0.94, green: 0.27, blue: 0.27, alpha: 1)
    static let blue = NSColor(srgbRed: 0.23, green: 0.51, blue: 0.96, alpha: 1)
    static let purple = NSColor(srgbRed: 0.62, green: 0.35, blue: 0.95, alpha: 1)
    /// Brand "Nib" blue (#3446E0); lighter (#5463F0) on dark backgrounds so it keeps its contrast.
    static let accentNS = NSColor(name: "EmendNib") { a in
        a.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(srgbRed: 0x54 / 255, green: 0x63 / 255, blue: 0xF0 / 255, alpha: 1)
            : NSColor(srgbRed: 0x34 / 255, green: 0x46 / 255, blue: 0xE0 / 255, alpha: 1)
    }
    static let accent = Color(nsColor: accentNS)
}

import SwiftUI

/// Accent-filled button that stays colored in panels that never become key (system prominent buttons turn gray there).
extension Theme {
    /// Text colours for Emend's floating cards. They sit over other apps, where the system's dimmed "secondary"
    /// greys (and anything that blends with what's behind) wash out, so these are plain label colour at set strengths.
    static let cardText = Color(nsColor: .labelColor)
    static let cardTextSoft = Color(nsColor: .labelColor).opacity(0.78)
    static let cardTextFaint = Color(nsColor: .labelColor).opacity(0.62)
    /// Brand blue for text: the usual accent is too dark to read as small text on a dark card, so dark mode gets a
    /// lighter one (#99A4FF, about 7:1 on the card; light mode keeps #3446E0, about 7:1 on white).
    static let link = Color(nsColor: NSColor(name: "EmendLink") { a in
        a.bestMatch(from: [.darkAqua, .vibrantDark]) != nil
            ? NSColor(srgbRed: 0.60, green: 0.64, blue: 1.0, alpha: 1) : NSColor(srgbRed: 0.204, green: 0.275, blue: 0.878, alpha: 1)
    })
}

/// The background of a floating card: nearly solid, so the text on it reads the same over a white page or a dark one.
struct CardSurface: ViewModifier {
    var radius: CGFloat = 14
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.93), in: shape)
            .background(.regularMaterial, in: shape)
            .overlay(shape.strokeBorder(Color(nsColor: .labelColor).opacity(0.14)))
    }
}

extension View {
    func cardSurface(radius: CGFloat = 14) -> some View { modifier(CardSurface(radius: radius)) }
}

struct PrimaryButtonStyle: ButtonStyle {
    /// Stretch to the available width (big call-to-action buttons).
    var fullWidth = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .fixedSize(horizontal: !fullWidth, vertical: true)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, fullWidth ? 8 : 5)
            .background(Theme.accent.opacity(configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .fixedSize()
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Theme.cardText)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Color(nsColor: .labelColor).opacity(configuration.isPressed ? 0.22 : 0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color(nsColor: .labelColor).opacity(0.12)))
            .contentShape(Rectangle())
    }
}

/// The Emend glyph (a nib writing a squiggle) as a tintable image, from the bundled menu bar template.
struct BrandGlyph: View {
    var size: CGFloat = 16
    private static let image = Bundle.main.image(forResource: "MenuIcon")

    var body: some View {
        if let img = Self.image {
            Image(nsImage: img).renderingMode(.template).resizable().interpolation(.high)
                .aspectRatio(contentMode: .fit).frame(width: size, height: size)
        } else {
            Image(systemName: "pencil.line").font(.system(size: size * 0.85, weight: .semibold))
        }
    }
}
