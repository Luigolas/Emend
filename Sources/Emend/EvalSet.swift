import Foundation

/// Sentences with known answers, for `--evaltest MODEL_ID`. It scores the whole grammar pipeline (model reply, diff,
/// safety checks), so a change to the prompt or the checks can be measured instead of guessed.
enum EvalSet {
    /// A sentence with mistakes and every acceptable corrected form.
    static let mistakes: [(wrong: String, right: [String])] = [
        ("I has a apple and it are red.", ["I have an apple and it is red."]),
        ("She don't like coffee.", ["She doesn't like coffee."]),
        ("They was late for the meeting.", ["They were late for the meeting."]),
        ("He go to school every day.", ["He goes to school every day."]),
        ("The list of items are on the table.", ["The list of items is on the table."]),
        ("I seen that movie last week.", ["I saw that movie last week."]),
        ("She has went to the store.", ["She has gone to the store.", "She went to the store."]),
        ("We was happy with the results.", ["We were happy with the results."]),
        ("Me and him went to the park.", ["He and I went to the park.", "Him and I went to the park."]),
        ("There is many reasons for this.", ["There are many reasons for this."]),
        ("Their going to the store tomorrow.", ["They're going to the store tomorrow."]),
        ("Its a beautiful day outside.", ["It's a beautiful day outside."]),
        ("The dog wagged it's tail.", ["The dog wagged its tail."]),
        ("Your welcome to join us.", ["You're welcome to join us."]),
        ("I like this more then that.", ["I like this more than that."]),
        ("He did good on the test.", ["He did well on the test."]),
        ("Who's book is this?", ["Whose book is this?"]),
        ("The weather will effect our plans.", ["The weather will affect our plans."]),
        ("I could of done it better.", ["I could have done it better."]),
        ("Be careful not to loose your keys.", ["Be careful not to lose your keys."]),
        ("I recieve many emails every day.", ["I receive many emails every day."]),
        ("We will definately be there.", ["We will definitely be there."]),
        ("That was a seperate issue.", ["That was a separate issue."]),
        ("The goverment announced new rules.", ["The government announced new rules."]),
        ("It occured to me yesterday.", ["It occurred to me yesterday."]),
        ("She is very beautifull.", ["She is very beautiful."]),
        ("I will see you tommorow.", ["I will see you tomorrow."]),
        ("This is neccessary for the project.", ["This is necessary for the project."]),
        ("He is a proffesional writer.", ["He is a professional writer."]),
        ("Thank you for your assistence.", ["Thank you for your assistance."]),
        ("I went to store to buy milk.", ["I went to the store to buy milk."]),
        ("She is best player on the team.", ["She is the best player on the team."]),
        ("He gave me an advice.", ["He gave me advice.", "He gave me some advice.", "He gave me a piece of advice."]),
        ("I have a umbrella in my bag.", ["I have an umbrella in my bag."]),
        ("It took a hour to finish.", ["It took an hour to finish."]),
        ("i think we should leave now.", ["I think we should leave now."]),
        ("we met on monday in paris.", ["We met on Monday in Paris."]),
        ("Dont forget to call me.", ["Don't forget to call me."]),
        ("I cant believe it worked.", ["I can't believe it worked."]),
        ("The teams results were good.", ["The team's results were good.", "The teams' results were good."]),
        ("However we decided to stay.", ["However, we decided to stay."]),
        ("After lunch we went home.", ["After lunch, we went home."]),
        ("I am agree with you.", ["I agree with you."]),
        ("She is married with a doctor.", ["She is married to a doctor."]),
        ("I am living here since 2019.", ["I have been living here since 2019.", "I have lived here since 2019."]),
        ("He explained me the problem.", ["He explained the problem to me."]),
        ("I look forward to hear from you.", ["I look forward to hearing from you."]),
        ("Everyone have their own opinion.", ["Everyone has their own opinion."]),
        ("The informations are useful.", ["The information is useful."]),
        ("I didn't went to the party.", ["I didn't go to the party."]),
        ("She can sings very well.", ["She can sing very well."]),
        ("This is the the best option.", ["This is the best option."]),
        ("They're waiting for to get into the better place.", ["They're waiting to get into the better place.", "They're waiting to get into a better place."]),
        ("Love to see how they improveing.", ["Love to see how they're improving.", "Love to see how they are improving.", "Love to see how they improving."]),
        ("John has been passed away.", ["John has passed away.", "John passed away."]),
        ("How many money do you have?", ["How much money do you have?"]),
        ("I have less friends than you.", ["I have fewer friends than you."]),
        ("She speak three languages.", ["She speaks three languages."]),
        ("We discussed about the plan.", ["We discussed the plan."]),
        ("If I would have known, I would have come.", ["If I had known, I would have come."]),
    ]

    /// Correct sentences. The checker must leave every one of these alone.
    static let correct: [String] = [
        "John died.", "John is dead.", "John is deceased.", "Thanks for your help.", "I'll send it over this afternoon.",
        "The meeting starts at ten.", "She has lived in Paris since 2019.", "We were happy with the results.",
        "Could you send me the report by Friday?", "Let me know if you have any questions.", "It's a beautiful day outside.",
        "The dog wagged its tail.", "They're going to the store tomorrow.", "I look forward to hearing from you.",
        "He gave me some good advice.", "After lunch, we went home.", "However, we decided to stay.",
        "The data shows a clear trend.", "I don't think that's a good idea.", "We need to finish this before the deadline.",
        "Sorry for the late reply.", "The team's results were better than expected.", "Who is coming to dinner tonight?",
        "I had had enough by then.", "lol that sounds great", "ok see you at 5", "Running a bit late, be there soon.",
        "Please find the invoice attached.", "The quick brown fox jumps over the lazy dog.", "She said that that was fine.",
    ]

    /// `original` with every fix applied, last to first.
    static func apply(_ issues: [LocalIssue], to original: String) -> String {
        var ns = original as NSString
        for i in issues.sorted(by: { $0.location > $1.location }) where i.location + i.length <= ns.length {
            ns = ns.replacingCharacters(in: NSRange(location: i.location, length: i.length), with: i.replacement) as NSString
        }
        return ns as String
    }

    static func normal(_ s: String) -> String {
        s.replacingOccurrences(of: "’", with: "'").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Runs the set through `client` in batches and prints the score. Returns (mistakes fixed, correct kept) as fractions.
    @MainActor
    static func run(_ client: LLMClient, verbose: Bool = true, firstLanguage: String? = nil) async -> (fixed: Double, kept: Double) {
        let system = CorrectPrompt.system(languageName: "English (US)", firstLanguage: firstLanguage)
        var fixed = 0, partly = 0, kept = 0
        var misses: [String] = []
        let start = Date()

        var modelSaid: [String: String] = [:]   // what the model returned, to tell its misses from the safety checks
        func check(_ batch: [String]) async -> [[LocalIssue]] {
            var byID: [Int: String] = [:]
            for (i, s) in batch.enumerated() { byID[i + 1] = s }
            let user = CheckPrompt.user(byID.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
            guard let raw = try? await client.complete(system: system, messages: [.init(role: .user, text: user)], jsonSchema: CorrectPrompt.schema, purpose: .check),
                  let parsed = CorrectPrompt.parse(raw, sentences: byID) else { return batch.map { _ in [] } }
            if let d = extractJSONObject(raw), let r = try? JSONDecoder().decode(CorrectPrompt.Reply.self, from: d) {
                for item in r.sentences { if let o = byID[item.id] { modelSaid[o] = item.text } }
            }
            // As in the app: the offline rules add what the model left alone.
            return batch.indices.map { i in
                var list = parsed[i + 1] ?? []
                for r in LocalRules.find(batch[i], languageCode: "en", includeConciseness: false)
                where !list.contains(where: { NSIntersectionRange(NSRange(location: $0.location, length: $0.length), r.range).length > 0 }) {
                    list.append(LocalIssue(location: r.range.location, length: r.range.length, kind: r.kind, original: r.original, replacement: r.replacement, explanation: r.explanation))
                }
                return list
            }
        }

        for chunk in stride(from: 0, to: mistakes.count, by: 4).map({ Array(mistakes[$0..<min($0 + 4, mistakes.count)]) }) {
            let results = await check(chunk.map(\.wrong))
            for (c, issues) in zip(chunk, results) {
                let out = normal(apply(issues, to: c.wrong))
                if c.right.map(normal).contains(out) { fixed += 1 }
                else {
                    if !issues.isEmpty { partly += 1 }
                    misses.append("  miss  \(c.wrong)\n        model: \(modelSaid[c.wrong] ?? "-")\n        got:   \(out)\n        want:  \(c.right[0])")
                }
            }
        }
        for chunk in stride(from: 0, to: correct.count, by: 4).map({ Array(correct[$0..<min($0 + 4, correct.count)]) }) {
            let results = await check(chunk)
            for (c, issues) in zip(chunk, results) {
                if issues.isEmpty { kept += 1 }
                else { misses.append("  WRONG FLAG  \(c)\n        model: \(modelSaid[c] ?? "-")\n        →  \(apply(issues, to: c))") }
            }
        }
        let f = Double(fixed) / Double(mistakes.count), k = Double(kept) / Double(correct.count)
        if verbose { misses.forEach { print($0) } }
        print(String(format: "Mistakes fully fixed: %d/%d (%.0f%%), changed but not exact: %d", fixed, mistakes.count, f * 100, partly))
        print(String(format: "Correct sentences left alone: %d/%d (%.0f%%)", kept, correct.count, k * 100))
        print(String(format: "Time: %.0fs for %d sentences", Date().timeIntervalSince(start), mistakes.count + correct.count))
        return (f, k)
    }

    /// Next-word cases: the text, what's on screen (the conversation), and the acceptable ways the suggestion may start.
    /// An empty `expect` means nothing can be predicted there, so showing nothing is the right answer.
    struct Suggest { var before: String; var screen = ""; var expect: [String] }
    static let suggestions: [Suggest] = [
        .init(before: "Let me know if you have any", expect: ["questions"]),
        .init(before: "I hope this email finds you", expect: ["well"]),
        .init(before: "Thanks for the upd", expect: ["ate"]),
        .init(before: "Please find the attached invo", expect: ["ice"]),
        .init(before: "Sorry for the late rep", expect: ["ly"]),
        .init(before: "Looking forward to hearing from", expect: ["you"]),
        .init(before: "Our queries were taking too", expect: ["long", "much"]),
        .init(before: "I'm out of the office until Monday with limited access to", expect: ["email", "my email"]),
        .init(before: "If you have any questions,", expect: ["please", "feel free", "let me know", "don't hesitate", "just"]),
        .init(before: "omg congrats on the new job!! when do you", expect: ["start"]),
        .init(before: "I'll send it over as soon as", expect: ["possible", "I can", "I"]),
        .init(before: "Thank you so much for your", expect: ["help", "time", "support", "patience", "kind"]),
        .init(before: "Have a great", expect: ["day", "weekend", "week", "evening", "time"]),
        .init(before: "It was nice to meet", expect: ["you"]),
        .init(before: "Could you please let me", expect: ["know"]),
        .init(before: "The contract renewal is due on", expect: []),
        .init(before: "The meeting has been moved to", expect: []),
        .init(before: "My phone number is", expect: []),
        .init(before: "Groceries: eggs, milk, bread,", expect: []),
        .init(before: "In this paper, we propose a novel approach to", expect: []),
        // With the conversation on screen
        .init(before: "Not yet. I'll let you know as soon as", screen: "Priya 6:47 PM\nIs the release build ready for QA yet?", expect: ["it's", "it is", "it"]),
        .init(before: "Sure, I can send you the", screen: "Sam 2:10 PM\nCan you send me the slides from yesterday's workshop?", expect: ["slides"]),
        .init(before: "Yes, Friday works for", screen: "Maya 9:02 AM\nDoes Friday at 3 work for a quick call?", expect: ["me", "a quick call"]),
        .init(before: "Thanks, I got the", screen: "Tom 4:15 PM\nI just emailed you the invoice. Did it arrive?", expect: ["invoice"]),
        .init(before: "Happy birthday! Hope you have a great", screen: "Alex 8:00 AM\nIt's my birthday today!", expect: ["day", "one", "birthday"]),
        .init(before: "No problem, see you", screen: "Lee 1:30 PM\nRunning 10 minutes late, sorry!", expect: ["soon", "then", "in", "there", "when"]),
    ]

    /// Scores next-word suggestions with a local model: how often a shown suggestion starts the right way, how often
    /// something is shown where it should be, and how often nothing is shown where nothing can be known.
    @MainActor
    static func runSuggestions(path: String) async -> (right: Double, quiet: Double) {
        var shown = 0, right = 0, wanted = 0, quiet = 0, unknown = 0
        for c in suggestions {
            let ctx = Autocomplete.Context(screen: c.screen, app: c.screen.isEmpty ? "Mail" : "Slack", window: nil, field: nil, after: "")
            // As in the app: no request at all where suggesting isn't worth it (lists, sentence starts).
            let raw = Autocomplete.worthSuggesting(c.before) ? await Autocomplete.localSuggestion(before: c.before, context: ctx, length: .phrase, path: path) : ""
            let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
            if c.expect.isEmpty {
                unknown += 1
                if s.isEmpty { quiet += 1 } else { print("  should be quiet  \(c.before)[\(raw)]") }
                continue
            }
            wanted += 1
            guard !s.isEmpty else { print("  nothing shown    \(c.before)"); continue }
            shown += 1
            if c.expect.contains(where: { s.hasPrefix($0.lowercased()) }) { right += 1 } else { print("  off target       \(c.before)[\(raw)]") }
        }
        let r = shown == 0 ? 0 : Double(right) / Double(shown), q = Double(quiet) / Double(max(unknown, 1))
        print(String(format: "Suggestions shown: %d/%d, right: %d/%d (%.0f%%). Quiet where nothing can be known: %d/%d (%.0f%%)", shown, wanted, right, shown, r * 100, quiet, unknown, q * 100))
        return (r, q)
    }

    /// A sentence with one word in another language, and the English words that are right in its place.
    static let foreign: [(before: String, language: String, expect: [String])] = [
        ("Could you pass me the cuchara ", "es", ["spoon"]),
        ("I left my llaves ", "es", ["keys"]),
        ("We need more tiempo ", "es", ["time"]),
        ("The reunión ", "es", ["meeting"]),
        ("She bought a new coche ", "es", ["car"]),
        ("I will send the factura ", "es", ["invoice", "bill"]),
        ("Thanks for your ayuda ", "es", ["help"]),
        ("The report is almost listo ", "es", ["ready", "done", "finished"]),
        ("Can we talk mañana ", "es", ["tomorrow"]),
        ("I need the Schlüssel ", "de", ["key", "keys"]),
        ("The Rechnung ", "de", ["invoice", "bill"]),
        ("We have a Besprechung ", "de", ["meeting", "discussion"]),
        ("Thanks for your Geduld ", "de", ["patience"]),
        ("I will call you morgen ", "de", ["tomorrow"]),
        ("The deadline is nächste ", "de", ["next"]),
        ("I bought some pain ", "fr", ["bread"]),
        ("Thanks for the cadeau ", "fr", ["gift", "present"]),
        ("See you demain ", "fr", ["tomorrow"]),
        ("The réunion ", "fr", ["meeting"]),
        ("I lost my clés ", "fr", ["keys"]),
    ]

    /// Scores "word from your other language": is the word spotted, and is the translation right.
    @MainActor
    static func runForeign(_ client: LLMClient) async -> Double {
        let english = WritingLanguage.all.first { $0.code == "en-US" } ?? WritingLanguage.all[0]
        var spotted = 0, right = 0
        for c in foreign {
            guard let other = WritingLanguage.all.first(where: { $0.code == c.language }),
                  let f = Autocomplete.foreignWord(c.before, main: english, other: other) else { print("  not spotted   \(c.before)"); continue }
            spotted += 1
            let t = await Autocomplete.translateWord(f.word, sentence: c.before, from: other.name, to: english.name, client: client) ?? ""
            if c.expect.contains(where: { t.lowercased() == $0 || t.lowercased().hasSuffix(" " + $0) }) { right += 1 } else { print("  wrong word    \(c.before)→ [\(t)] want \(c.expect[0])") }
        }
        print(String(format: "Foreign words spotted: %d/%d, translated right: %d/%d (%.0f%%)", spotted, foreign.count, right, foreign.count, Double(right) / Double(foreign.count) * 100))
        return Double(right) / Double(foreign.count)
    }

    /// Sentences in other languages: one with a mistake (and its accepted fixes) and one that is correct, per language.
    static let multilingual: [(code: String, wrong: String, right: [String], correct: String)] = [
        ("de", "Ich habe gestern ins Kino gegangen.", ["Ich bin gestern ins Kino gegangen."], "Wir treffen uns morgen um zehn Uhr."),
        ("de", "Er hat mir das Buch gegebt.", ["Er hat mir das Buch gegeben."], "Vielen Dank für Ihre Hilfe."),
        ("fr", "Je suis allé au magasin et j'ai acheter du pain.", ["Je suis allé au magasin et j'ai acheté du pain."], "Merci beaucoup pour votre aide."),
        ("fr", "Elle a manger une pomme.", ["Elle a mangé une pomme."], "Nous partons demain matin."),
        ("es", "Yo tiene dos hermanos.", ["Yo tengo dos hermanos."], "Muchas gracias por tu ayuda."),
        ("es", "Ellos fue al mercado ayer.", ["Ellos fueron al mercado ayer."], "Nos vemos mañana por la tarde."),
        ("it", "Io ha un cane.", ["Io ho un cane."], "Grazie mille per il tuo aiuto."),
        ("pt-BR", "Eu vai ao mercado amanhã.", ["Eu vou ao mercado amanhã."], "Muito obrigado pela sua ajuda."),
        ("nl", "Ik heb gisteren naar de winkel gegaan.", ["Ik ben gisteren naar de winkel gegaan."], "Bedankt voor je hulp."),
        ("sv", "Jag har gått till affären igår.", ["Jag gick till affären igår."], "Tack så mycket för hjälpen."),
        ("pl", "Ja idzie do sklepu.", ["Ja idę do sklepu.", "Idę do sklepu."], "Dziękuję bardzo za pomoc."),
        ("ja", "私は昨日学校に行きます。", ["私は昨日学校に行きました。"], "明日は十時に会いましょう。"),
        ("zh-Hans", "我昨天去学校了了。", ["我昨天去学校了。"], "谢谢你的帮助。"),
        ("ko", "나는 어제 학교에 갑니다.", ["나는 어제 학교에 갔습니다.", "나는 어제 학교에 갔어요."], "도와주셔서 감사합니다."),
    ]

    /// Scores the grammar pass in other languages, with that language's name in the prompt and its way of finding changes.
    @MainActor
    static func runMultilingual(_ client: LLMClient) async -> (fixed: Double, kept: Double) {
        var fixed = 0, kept = 0
        for c in multilingual {
            guard let lang = WritingLanguage.all.first(where: { $0.code == c.code }) else { continue }
            WordDiff.language = lang
            let byID = [1: c.wrong, 2: c.correct]
            let user = CheckPrompt.user([(1, c.wrong), (2, c.correct)])
            let raw = (try? await client.complete(system: CorrectPrompt.system(languageName: lang.name), messages: [.init(role: .user, text: user)],
                                                  jsonSchema: CorrectPrompt.schema, purpose: .check)) ?? ""
            let parsed = CorrectPrompt.parse(raw, sentences: byID, spaceless: lang.isSpaceless) ?? [:]
            let out = normal(apply(parsed[1] ?? [], to: c.wrong))
            if c.right.map(normal).contains(out) { fixed += 1 } else { print("  miss (\(lang.name))  \(c.wrong) → \(out)") }
            if (parsed[2] ?? []).isEmpty { kept += 1 } else { print("  WRONG FLAG (\(lang.name))  \(c.correct) → \(apply(parsed[2] ?? [], to: c.correct))") }
        }
        WordDiff.language = nil
        let n = Double(multilingual.count)
        print(String(format: "Other languages: mistakes fixed %d/%d (%.0f%%), correct sentences kept %d/%d (%.0f%%)", fixed, multilingual.count, Double(fixed) / n * 100, kept, multilingual.count, Double(kept) / n * 100))
        return (Double(fixed) / n, Double(kept) / n)
    }
}
