import AppKit

/// `Emend --selftest`: checks the parts that don't need a UI or a network (text splitting, reply parsing, spelling).
@MainActor
enum SelfTest {
    private static var failures = 0

    /// The modulus and exponent of an RSA public key as the system exports it (SEQUENCE { INTEGER, INTEGER }).
    private static func rsaNumbers(_ der: Data) -> (Data, Data)? {
        let b = [UInt8](der)
        var i = 0
        func length() -> Int? {
            guard i < b.count else { return nil }
            let first = Int(b[i]); i += 1
            if first < 128 { return first }
            var n = 0
            for _ in 0..<(first & 0x7f) { guard i < b.count else { return nil }; n = n << 8 | Int(b[i]); i += 1 }
            return n
        }
        func integer() -> Data? {
            guard i < b.count, b[i] == 0x02 else { return nil }
            i += 1
            guard let n = length(), i + n <= b.count else { return nil }
            defer { i += n }
            return Data(b[i..<(i + n)])
        }
        guard !b.isEmpty, b[0] == 0x30 else { return nil }
        i = 1
        guard length() != nil, let n = integer(), let e = integer() else { return nil }
        return (n, e)
    }

    private static func check(_ ok: Bool, _ name: String) {
        print(ok ? "  ok   \(name)" : "  FAIL \(name)")
        if !ok { failures += 1 }
    }

    static func run() -> Bool {
        print("Emend self-test")
        failures = 0

        // Sentences
        let text = "I has a apple.  This are good! Visit https://example.com today?\nNew line here."
        let s = TextTools.sentences(text)
        check(s.count == 4, "splits into 4 sentences (got \(s.count))")
        check(s.first?.text == "I has a apple.", "first sentence trimmed")
        if s.count > 1 {
            check((text as NSString).substring(with: s[1].range) == "This are good!", "sentence range maps back into text")
        }

        // Locate
        check(TextTools.locate("has", in: "I has a apple.") == NSRange(location: 2, length: 3), "locates exact span")
        check(TextTools.locate("I HAS", in: "I has a apple.") != nil, "locates ignoring case")
        check(TextTools.locate("nope", in: "I has a apple.") == nil, "missing span is nil")

        // Reply parsing
        let reply = """
        {"issues":[
          {"sentence":1,"kind":"grammar","original":"has","replacement":"have","explanation":"Use 'have' with 'I'."},
          {"sentence":1,"kind":"grammar","original":"a apple","replacement":"an apple","explanation":"Use 'an' before a vowel sound."},
          {"sentence":2,"kind":"clarity","original":"This are good!","replacement":"This is good!","explanation":"Clearer."},
          {"sentence":2,"kind":"grammar","original":"not in sentence","replacement":"x","explanation":""},
          {"sentence":9,"kind":"grammar","original":"a","replacement":"b","explanation":""},
          {"sentence":1,"kind":"grammar","original":"I","replacement":"I","explanation":"no-op"}
        ]}
        """
        let parsed = CheckPrompt.parse("Here you go: " + reply, sentences: [1: "I has a apple.", 2: "This are good!", 3: "Fine."])
        check(parsed != nil, "parses reply with extra text around JSON")
        check(parsed?[1]?.count == 2, "keeps 2 issues for sentence 1")
        check(parsed?[1]?.first?.location == 2, "issue located at right offset")
        check(parsed?[2]?.count == 1 && parsed?[2]?.first?.kind == .grammar, "drops unlocatable issue; one-word form fix becomes grammar")
        check(parsed?[3]?.isEmpty == true, "clean sentence cached as empty")
        check(parsed?[9] == nil, "ignores unknown sentence id")
        check(CheckPrompt.parse("not json", sentences: [1: "x"]) == nil, "bad reply is nil")

        // Prompt content
        let sys = CheckPrompt.system(.init(languageName: "English (US)", tone: .professional, strictness: .picky, toneCheck: false))
        check(sys.contains("Professional") && sys.contains("Never use the kind \"tone\""), "system prompt includes tone and kinds")
        check(CheckPrompt.user([(1, "Hi \"there\"")]).contains("\\\"there\\\""), "user payload is escaped JSON")

        // Chat prompt
        let turns = [ChatModel.Turn(prompt: "shorter", result: "Short."), ChatModel.Turn(prompt: "friendlier")]
        let msgs = ChatPrompt.messages(source: "A long sentence.", turns: turns)
        check(msgs.count == 3 && msgs[1].role == .assistant && msgs[2].text == "friendlier", "chat history replays refinements")
        check(ChatPrompt.clean("\"Hello there.\"") == "Hello there.", "strips wrapping quotes")
        check(ChatPrompt.clean("She said \"hi\" to me.") == "She said \"hi\" to me.", "keeps inner quotes")
        check(ChatPrompt.clean("Here is the revised text:\n\n\"Please send it.\"") == "Please send it.", "drops intro line and quotes")
        check(ChatPrompt.clean("Note: send it today.\nThanks") == "Note: send it today.\nThanks", "keeps a real first line")
        let g = GBNF.from(CheckPrompt.schema)
        if CommandLine.arguments.contains("--print-grammar") { print(g) }
        check(g.contains("root ::= \"{\" ws \"\\\"issues\\\"\"") && g.contains("\"\\\"spelling\\\"\" | ") && g.contains("string ::="), "JSON grammar built from schema")
        let g4 = LlamaEngine.format(template: "{{ '<|turn>user' }}", turns: [("system", "S"), ("user", "U")]) { _, _ in nil }
        check(g4 == "<|turn>system\nS<turn|>\n<|turn>user\nU<turn|>\n<|turn>model\n", "Gemma 4 prompt format")
        check(MacInfo.recommendedID(memoryGB: 8) == "qwen35-4b" && MacInfo.recommendedID(memoryGB: 16) == "gemma4-e2b" && MacInfo.recommendedID(memoryGB: 36) == "gemma4-e4b", "model recommendation by memory")

        // Phase 2: dictionary, strictness, quick actions, site matching
        let sys2 = CheckPrompt.system(.init(languageName: "English (US)", tone: .casual, strictness: .relaxed, toneCheck: false, dictionary: ["Emend", "Jaied"]))
        check(sys2.contains("Emend, Jaied") && sys2.contains("Only flag definite"), "prompt carries dictionary and strictness")
        let qa = ChatPrompt.messages(source: "Hi.", turns: [ChatModel.Turn(prompt: "Shorter", instruction: "Make it shorter.")])
        check(qa.first?.text.hasSuffix("Instruction: Make it shorter.") == true, "quick action sends its instruction")
        let s0 = AppSettings.shared
        let savedSites = s0.disabledSites
        s0.disabledSites = ["google.com"]
        check(s0.isDisabled(app: nil, host: "docs.google.com") && !s0.isDisabled(app: nil, host: "notgoogle.com"), "site rule covers subdomains only")
        s0.disabledSites = savedSites
        check(s0.isDisabled(app: "com.apple.Terminal", host: nil) || !s0.disabledApps.contains("com.apple.Terminal"), "disabled app rule")

        // Spelling
        let sp = TextTools.spelling("This is teh best exmaple of it.", language: "en", ignored: [])
        check(sp.contains { $0.original == "teh" }, "spell checker flags 'teh'")
        let sp2 = TextTools.spelling("This is teh best exmaple of it.", language: "en", ignored: ["teh"])
        check(!sp2.contains { $0.original == "teh" }, "dictionary words are not flagged")
        check(TextTools.isSkippable("API") && TextTools.isSkippable("user@x.com") && !TextTools.isSkippable("hello"), "skips acronyms and addresses")

        // Local punctuation rules
        let pt = "can you send me the report by tomorrow\nThanks for the help today. we should meet again soon\nAnd one more thing to do"
        let pis = TextTools.punctuation(TextTools.sentences(pt), skip: { _ in false })
        check(pis.contains { $0.original == "tomorrow" && $0.replacement == "tomorrow?" }, "question gets a question mark")
        check(pis.contains { $0.original == "soon" && $0.replacement == "soon." }, "missing full stop is flagged")
        check(pis.contains { $0.original == "can" && $0.replacement == "Can" } && pis.contains { $0.original == "we" && $0.replacement == "We" }, "lowercase sentence start is flagged")
        check(!pis.contains { $0.original == "today." }, "finished sentence is left alone")
        check(!pis.contains { $0.original == "do" }, "the end of the text needs no full stop")
        let chat = TextTools.punctuation(TextTools.sentences("ok, but how do I know which one\nnah bro, I think it works. is that the one\nis that one ready to print"), skip: { _ in false })
        check(!chat.contains { $0.kind == .capitalization && ["ok,", "nah"].contains($0.original) }, "casual openers keep their small letter")
        check(chat.contains { $0.original == "is" && $0.replacement == "Is" } && chat.contains { $0.original == "print" && $0.replacement == "print?" },
              "other sentence starts still get a capital, and a question its mark at the end of the text")
        let opener = CorrectPrompt.issues(from: "ok, i think original design works better", to: "Ok, I think the original design works better")
        check(opener.count == 2 && !opener.contains { $0.original == "ok," }, "the model's capital on a casual opener is dropped")
        check(ChatRules.isSplit("snapmaker", "snap maker") && ChatRules.isSplit("grammarly", "gram-marly") && !ChatRules.isSplit("alot", "allot") && !ChatRules.isSplit("recieve", "receive"), "a spelling fix that only splits a word is recognised")
        do {
            // What counts as a correction in chat text (ChatRules). Invented sentences, English unless said otherwise.
            let saved = WordDiff.language
            WordDiff.language = WritingLanguage.find("en-US")
            let fix = { (a: String, b: String) in CorrectPrompt.issues(from: a, to: b).map { "\($0.original)→\($0.replacement)" } }
            check(fix("ok i think it works fine now", "Ok, I think it works fine now") == ["ok→ok,", "i→I"], "chat: a casual opener keeps its small letter and still gets the model's comma")
            check(ChatRules.isCasualOpener("jajajaja") && ChatRules.isCasualOpener("hmmm,") && !ChatRules.isCasualOpener("Hmm") && !ChatRules.isCasualOpener("um")
                  && !ChatRules.isCasualOpener("home"), "chat: a stretched opener counts, an ordinary word doesn't")
            check(fix("lets do pick the blue one for now", "let's pick the blue one for now") == ["lets do→Let's"], "chat: an apostrophe fix that drops a word is kept, with the sentence's capital")
            check(fix("she said me that the shop was closed", "She told me that the shop was closed").contains("said→told"), "chat: say for tell is a correction, not a synonym")
            check(fix("Is there anyway to open it from here", "Is there any way to open it from here") == ["anyway→any way"], "chat: one word that should be two")
            check(fix("i use grammarly for all my emails", "I use grammar for all my emails") == ["i→I"], "chat: a name is not cut down to the word inside it")
            let numbers = fix("We have 34 open tickets since monday", "We have 43 open tickets since Monday")
            check(numbers == ["monday→Monday"] && fix("it costs 1000 euros and i like it", "It costs 1,000 euros and I like it").contains("1000→1,000"),
                  "chat: a number is not changed, only the way it is written")
            check(fix("btw i think the build is broken", "BTW, I think the build is broken") == ["i→I"]
                  && fix("I will send the report today", "I will not send the report today").isEmpty
                  && fix("My sister forgot his keys at home", "My sister forgot her keys at home") == ["his→her"]
                  && fix("We go there oftenly in the summer", "We go there often in the summer") == ["oftenly→often"],
                  "chat: capitals for shorthand and an added \"not\" are refused; his for her and a made-up word form are corrections")
            check(fix("I have 34 years and I work here since 2019", "I have been here for 34 years and I have worked here since 2019").isEmpty
                  && fix("I have 34 years and I work here since 2019", "I am 34 years old and I have worked here since 2019") == ["have→am", "years→years old", "work→have worked"]
                  && fix("We walk to the office every single day", "We didn't walk to the office every single day").isEmpty
                  && !fix("She has not never eaten sushi with us", "She has never eaten sushi with us").isEmpty && !fix("i dont like the new one", "I don't like the new one").isEmpty
                  && fix("I have 34 years and I work here since 2019", "I have 34 years of experience and I have worked here since 2019") == ["work→have worked"]
                  && fix("I woke at six and it are late", "I woke up at six and it is late") == ["woke→woke up", "are→is"]
                  && fix("What means this word in english", "What does this word mean in English") == ["english→English"]
                  && fix("The refund is $5 for each order", "The refund is €5 for each order").isEmpty
                  && fix("I hardly work on fridays", "I work hard on Fridays") == ["fridays→Fridays"]
                  && fix("I am no my way to the office", "I am on my way to the office") == ["no→on"]
                  && fix("Npm install fails on my machine", "npm install fails on my machine") == ["Npm→npm"]
                  && fix("they talk eachother every day and i like it", "They talk to each other every day and I like it").contains("eachother→to each other"),
                  "chat: a sentence with an added phrase is not applied in part; the small correction is")
            check(fix("You can open it before lunch", "You can't open it after lunch").isEmpty, "chat: a word is not swapped for its opposite")
            check(CorrectPrompt.kind(of: "ibm", to: "IBM") == .capitalization && CorrectPrompt.kind(of: "ok", to: "OK") == nil, "chat: an acronym name gets its capitals, \"ok\" doesn't")
            ChatRules.widerFixes = false
            check(!fix("she said me that the shop was closed", "She told me that the shop was closed").contains("said→told"), "chat: the wider rules can be turned off")
            ChatRules.widerFixes = true
            WordDiff.language = WritingLanguage.find("es")
            check(fix("haber si viene mañana por la tarde", "a ver si viene mañana por la tarde").first?.hasSuffix("→A ver") == true, "chat: a fix on the first word carries the sentence's capital")
            check(fix("Sino llegas pronto, empezamos sin ti", "Si no llegas pronto, empezamos sin ti") == ["Sino→Si no"], "chat: a negative that was run together is a spelling fix, not a change of meaning")
            WordDiff.language = saved
            let plainPrompt = CorrectPrompt.system(languageName: "English (US)"), hinted = CorrectPrompt.system(languageName: "English (US)", firstLanguage: "Spanish")
            check(!plainPrompt.contains("first language") && !plainPrompt.contains("\"id\":5") && hinted.contains("first language is Spanish") && hinted.contains("\"id\":5"),
                  "chat: the first language reaches the grammar prompt only when given")
            let es = WritingLanguage.find("es"), en = WritingLanguage.find("en-US")
            check(ChatRules.ownLanguage(of: "ok go ahead then", main: es, other: en) == en && ChatRules.ownLanguage(of: "vale, lo miro luego", main: es, other: en) == es
                  && ChatRules.ownLanguage(of: "ok", main: es, other: en) == nil && ChatRules.ownLanguage(of: "ok go ahead then", main: es, other: nil) == nil,
                  "chat: a short message is placed in one of the writer's two languages")
            let ends = TextTools.punctuation(TextTools.sentences("I think the first one works well\nThanks"), skip: { _ in false })
            check(!ends.contains { $0.replacement == "well." }, "chat: a short sign-off after the last sentence doesn't bring the full stop back")

            // The same rules in the live checker, where the spell checker also has a say.
            let live = { (text: String, corrected: String) -> [Issue] in
                let c = Checker()
                c.load(text)
                c.seed(sentence: text, corrected: corrected)
                return c.issues
            }
            let reads = AppSettings.shared.isActive
            let name = live("I bought a snapmaker printer yesterday", "I bought a Snapmaker printer yesterday")
            check(name.contains { $0.replacement == "Snapmaker" } && !name.contains { $0.replacement.contains(" ") }, "chat live: a name the spell checker doesn't know is capitalised, not cut in two")
            let untouched = live("I bought a snapmaker printer yesterday", "I bought a snapmaker printer yesterday")
            check(!reads || !untouched.contains { $0.original == "snapmaker" && $0.replacement.contains(" ") }, "chat live: a guessed split is not shown while the AI reads the text")
            let glued = live("I see them everytime I go to the office", "I see them everytime I go to the office")
            check(glued.contains { $0.original == "everytime" && $0.replacement == "every time" }, "chat live: a real run-together word is still offered when the model leaves it")
            let wide = live("Please accept it at sysyem level for me today", "Please accept it at the system level for me today")
            check(wide.contains { $0.original == "sysyem" && $0.replacement == "the system" } && !wide.contains { $0.replacement == "system" },
                  "chat live: the AI's fix with an added word beats the spell checker's")
            let dropped = live("I will definately go to the office with them tomorrow", "I will go to the office with them tomorrow")
            check(dropped.contains { $0.replacement == "definitely" } && !dropped.contains { $0.replacement == "will" }, "chat live: the model can't drop a misspelled word; the spell checker fixes it")
            let made = live("She teached me how to use it yesterday", "She taught me how to use it yesterday")
            let named = live("I use the grammarly every day for my emails", "I use Grammarly every day for my emails")
            check(made.contains { $0.original == "teached" && $0.replacement == "taught" } && named.contains { $0.replacement == "Grammarly" },
                  "chat live: a made-up verb form and a name with an article take the model's fix, not a spell checker guess")
            // A word of the writer's other language, put in quotation marks, is a term: left alone there and elsewhere.
            if NSSpellChecker.shared.availableLanguages.contains(es.spellCode) {
                let asked = "I registered as \"autonomo\" last year, so I pay the autonomo fee every month."
                check(ChatRules.isBorrowed("autonomo", checked: en, from: [es]) && ChatRules.isBorrowed("posible", checked: en, from: [es])
                      && !ChatRules.isBorrowed("recomended", checked: en, from: [es]) && !ChatRules.isBorrowed("folder", checked: en, from: [es])
                      && !ChatRules.isBorrowed("autonomo", checked: en, from: []), "terms: a word of the writer's other language is told from a misspelling")
                check(ChatRules.terms(in: asked, checked: en, from: [es]) == ["autonomo"] && ChatRules.terms(in: "Use the \"recomended\" setting, it's fine", checked: en, from: [es]).isEmpty
                      && ChatRules.terms(in: "I don't know, it's the 'posible' one", checked: en, from: [es]) == ["posible"], "terms: only a quoted word of the other language is a term")
                check(ChatRules.changesTerm("\"autonomo\",", "\"autonomy\",", ["autonomo"]) && !ChatRules.changesTerm("as \"autonomo\",", "as an \"autonomo\",", ["autonomo"])
                      && !ChatRules.changesTerm("posible", "possible", ["autonomo"]), "terms: a fix may add to a term but not change it")
                check(ChatRules.terms(in: "my activity as \"autonomo,\" could you sort it", checked: en, from: [es]) == ["autonomo"]
                      && ChatRules.changesTerm("this autonomo folder", "this folder", ["autonomo"]) && ChatRules.changesTerm("as \"autonomo\" in the autonomo way", "as \"autonomo\" in the usual way", ["autonomo"]),
                      "terms: a comma inside the quotation marks, and a fix that drops one of two mentions")
                ChatRules.ownForTests = [es, en]
                let term = live(asked, asked.replacingOccurrences(of: "autonomo", with: "autonomy"))
                check(!term.contains { $0.original.contains("autonomo") }, "terms live: neither the model nor the spell checker changes a quoted term")
                let article = live(asked, asked.replacingOccurrences(of: "as \"autonomo\"", with: "as an \"autonomo\""))
                check(article.contains { $0.replacement == "as an" } && !article.contains { $0.original.contains("autonomo") }, "terms live: a fix next to a term is still offered")
                let owned = "I work as an \"autonomo\" and the autonomo's taxes are high for most autonomos"
                check(!live(owned, owned).contains { $0.original.contains("autonomo") }, "terms live: a term's plural and possessive are left alone too")
                // Without quotation marks the model decides, and the spell checker's guess only shows when it gave no verdict.
                let reply = { (text: String, corrected: String?) -> [Issue] in
                    let c = Checker()
                    c.load(text)
                    c.seedReply(sentence: text, corrected: corrected)
                    return c.issues
                }
                let plain = "It is not posible to print this part today"
                check(!reads || !reply(plain, plain).contains { $0.original == "posible" }, "terms live: a word of the other language that the model kept gets no spell checker guess")
                check(reply(plain, plain.replacingOccurrences(of: "posible", with: "possible")).contains { $0.original == "posible" && $0.replacement == "possible" }
                      && live("I think the precio they sent is fine for them today", "I think the price they sent is fine for them today").contains { $0.replacement == "price" },
                      "terms live: the model's fix for such a word is shown")
                check(reply("I have 34 years and it is not posible to work here", "I have been here for 34 years and it is not possible to work here").contains { $0.original == "posible" && $0.replacement == "possible" }
                      && reply(plain, nil).contains { $0.original == "posible" }, "terms live: when the model's reply is refused or missing, the spell checker's fix shows")
                check(!reads || !reply("She is preparing her oposiciones this year", "She is preparing for her civil service exams this year").contains { $0.original == "oposiciones" },
                      "terms live: a term the model translated doesn't bring the spell checker's guess back")
                // The other way round, and short words: English put into a Spanish message is left as it is.
                let guess = { (w: String, r: String) in Issue(range: NSRange(location: 0, length: (w as NSString).length), kind: .spelling, original: w, replacement: r, explanation: "") }
                check(ChatRules.isBorrowedGuess(guess("easy", "esa"), checked: es) && ChatRules.isFarBorrowedGuess(guess("easy", "esa"), checked: es)
                      && !ChatRules.isFarBorrowedGuess(guess("hacr", "hacer"), checked: es),
                      "terms: a guess that turns a short word of the other language into an unrelated word is never shown")
                let swap = { (w: String, r: String) in Issue(range: NSRange(location: 0, length: (w as NSString).length), kind: .grammar, original: w, replacement: r, explanation: "") }
                check(ChatRules.translatesBorrowedWord(swap("easy.", "de fácil."), checked: es) && !ChatRules.translatesBorrowedWord(swap("easy", "easy,"), checked: es)
                      && !ChatRules.translatesBorrowedWord(swap("posible", "possible"), checked: en) && !ChatRules.translatesBorrowedWord(swap("precio", "price"), checked: en),
                      "terms: in the writer's main language a word of their other one is never translated")
                check(!ChatRules.isFarBorrowedGuess(guess("posible", "possible"), checked: en) && !ChatRules.isFarBorrowedGuess(guess("diferente", "different"), checked: en),
                      "terms: a guess a letter or so away from such a word is still left to the model")
                ChatRules.ownForTests = nil
            }
            // Natural wording (blue): the model's version of a sentence, cut into phrases.
            WordDiff.language = en
            let blue = { (a: String, b: String) in NaturalPrompt.issues(from: a, to: b).map { "\($0.original)>\($0.replacement)" } }
            let party = "We made a party for her birthday and it was very funny."
            check(blue(party, "We threw a party for her birthday and it was really fun.") == ["made>threw", "very funny.>really fun."]
                  && NaturalPrompt.issues(from: party, to: "We threw a party for her birthday and it was really fun.").allSatisfy { $0.kind == .clarity }
                  && blue(party, party).isEmpty, "natural: each phrase the model worded differently is one blue suggestion")
            check(blue("Could you put some order in this folder?", "Would you mind organising these files for me, please?").isEmpty
                  && blue("ok see you at 5 then, bring the cable", "OK, see you at 5 then. Bring the cable.").isEmpty
                  && blue("I will send it tomorrow morning for sure", "I'll send it tomorrow morning for sure").isEmpty
                  && blue("It costs 30 euros and arrives in two days", "It costs 35 euros and arrives in two days").isEmpty,
                  "natural: a rewrite, punctuation, a contraction or a changed number is not a wording suggestion")
            check(blue("In the actuality I work from home three days per week.", "I currently work from home three days per week.") == ["In the actuality I>I currently"]
                  && blue("ok bro, I will decide tomorrow and I say you something", "ok bro, I will decide tomorrow and let you know") == ["I say you something>let you know"],
                  "natural: changes a word apart are one phrase, not halves that make no sense alone")
            check(blue("I passed the afternoon on it, so tell me if you have some doubt and we made a party after, it was very funny",
                       "I spent the afternoon on it, so let me know if you have any questions and we threw a party after, it was really fun").isEmpty,
                  "natural: more than three changes in a sentence is a rewrite in pieces")
            if !AppSettings.shared.disabledKinds.contains(.clarity) {
                Checker.naturalForTests = true
                let c = Checker()
                let typed = "I passed the whole afternoon in the printer and it were very funny."
                c.load(typed)
                c.seed(sentence: typed, fixes: CorrectPrompt.issues(from: typed, to: "I passed the whole afternoon in the printer and it was very funny."),
                       natural: NaturalPrompt.issues(from: typed, to: "I spent the whole afternoon on the printer and it was really fun."))
                let offers = c.issues.filter { $0.kind == .clarity }
                check(offers.contains { $0.original == "passed" && $0.replacement == "spent" } && !offers.contains { $0.original.contains("were") }
                      && c.issues.contains { $0.original == "were" && $0.replacement == "was" }, "natural live: a blue suggestion that touches a marked mistake waits for it")
                let reds = c.issues.filter { !$0.kind.isSentenceLevel }
                let fixed = GrammarService.applyAll(reds, to: typed)
                c.didAccept(reds)
                c.load(fixed)
                check(fixed.contains("it was") && !c.hasNatural(fixed), "natural live: after the mistake is fixed the sentence is asked about again")
                let clean = "I passed the whole afternoon there and we made a party later."
                c.load(clean)
                c.seed(sentence: clean, fixes: [], natural: NaturalPrompt.issues(from: clean, to: "I spent the whole afternoon there and we threw a party later."))
                let first = c.issues.filter { $0.original == "passed" }
                let after = GrammarService.applyAll(first, to: clean)
                c.didAccept(first)
                c.load(after)
                let left = c.issues.filter { $0.kind == .clarity }
                check(first.count == 1 && left.count == 1 && left[0].original == "made" && (after as NSString).substring(with: left[0].range) == "made",
                      "natural live: taking one blue suggestion leaves the other in its place")
                Checker.naturalForTests = nil
                ChatRules.ownForTests = [es, en]
                let mixed = Issue(range: NSRange(location: 0, length: 8), kind: .clarity, original: "así easy", replacement: "así de fácil", explanation: "")
                let plainOffer = Issue(range: NSRange(location: 0, length: 6), kind: .clarity, original: "passed", replacement: "spent", explanation: "")
                check(!NSSpellChecker.shared.availableLanguages.contains(es.spellCode) || (NaturalPrompt.dropsBorrowedWord(mixed, checked: es) && !NaturalPrompt.dropsBorrowedWord(plainOffer, checked: en)),
                      "natural: a suggestion never takes away a word of the writer's other language")
                ChatRules.ownForTests = nil
            }
            check(ChatRules.unanswered("{\"sentences\":[{\"id\":1,\"text\":\"\"},{\"id\":2,\"text\":\"Fine.\"}]}", sentences: [1: "It is fine.", 2: "Fine.", 3: "Ok then."]) == [1, 3]
                  && ChatRules.unanswered("not json", sentences: [1: "It is fine."]).isEmpty, "chat: a sentence the model returned empty or left out counts as unanswered")
            // A moved word is one suggestion, not an addition here and a removal there.
            check(fix("It never worked for me, so that was my plan really in this case", "It never worked for me, so that was really my plan in this case") == ["was my plan really→was really my plan"]
                  && fix("That was a detail only, to be honest", "That was only a detail, to be honest") == ["was a detail only,→was only a detail,"]
                  && fix("I like very much this printer and it are fast", "I like this printer very much and it is fast") == ["like very much this printer→like this printer very much", "are→is"]
                  && fix("Only I want to print the first layer of the second plate of the big model today", "I want to print the first layer of the second plate of the big model today only").isEmpty
                  && fix("He go their every day", "He goes there every day") == ["go→goes", "their→there"]
                  && fix("I don't know how is it called here", "I don't know what it is called here") == ["how is it→what it is"]
                  && fix("This is how the screen looks like", "This is what the screen looks like") == ["how→what"],
                  "chat: a moved word is offered as one change, and a move too far to show is not offered in halves")
            // A moved phrase is one suggestion with the changes next to it, never the removal alone.
            check(fix("I have saved on the desktop the pdf you want: here", "I have saved the PDF you want in the desktop: here") == ["on the desktop the pdf you want:→the PDF you want in the desktop:"]
                  && fix("I have saved on the desktop the file you want and it are big", "I have saved the file you want on the desktop and it is big") == ["on the desktop the file you want→the file you want on the desktop", "are→is"],
                  "chat: a moved phrase is one suggestion, not a word taken out on its own")
            check(fix("The guide is at https://example.com/guides/pla_and_petg and petg is dry", "The guide is at https://example.com/guides/PLA_and_PETG and PETG is dry") == ["petg→PETG"]
                  && fix("Write to ana@example.com about petg", "Write to Ana@example.com about PETG") == ["petg→PETG"],
                  "chat: a change inside a link or an address is not offered")
            check(fix("The answer was correct?", "The answer was correct.").isEmpty && fix("so i can print it right?", "so I can print it, right?") == ["i→I", "it→it,"]
                  && fix("You was there?", "You were there?") == ["was→were"],
                  "chat: a question mark is never turned into a full stop, and the comma before a closing question is offered")
            // The same for every check, on the live checker: no full stop after a link, no spelling fix inside one.
            let linked = Checker()
            let withLink = "I have saved the file you want here: wiki.example.com/en/some_page/pla_and_petg\nIn any case, the petg are dry now and it works"
            linked.load(withLink)
            let linkAt = (withLink as NSString).range(of: "wiki.example.com/en/some_page/pla_and_petg")
            check(ChatRules.links(in: withLink) == [linkAt] && ChatRules.links(in: "see https://example.com/a, or ana@example.com") .count == 2
                  && ChatRules.links(in: "input/output. Then and/or this 3/4 v1.2") .isEmpty
                  && TextTools.punctuation(TextTools.sentences(withLink), skip: { _ in false }).contains { NSIntersectionRange($0.range, linkAt).length > 0 }
                  && !linked.issues.contains { NSIntersectionRange($0.range, linkAt).length > 0 },
                  "links: no check offers a change to a link, not even a full stop after it")
            let whole = Issue(range: NSRange(location: 0, length: (withLink as NSString).length), kind: .clarity, original: withLink, replacement: withLink.replacingOccurrences(of: "I have saved", with: "I saved"), explanation: "")
            let dotted = Issue(range: linkAt, kind: .punctuation, original: "x", replacement: (withLink as NSString).substring(with: linkAt) + ".", explanation: "")
            check(!ChatRules.breaksLink(whole, links: [linkAt], in: withLink as NSString) && ChatRules.breaksLink(dotted, links: [linkAt], in: withLink as NSString),
                  "links: a rewrite that keeps the link as it was is still offered")
            // AI cost: what a reply says it used, added up per day and kind.
            let routed = Usage.openAI(["usage": ["prompt_tokens": 900, "completion_tokens": 100, "cost": 0.00014]], model: "anthropic/claude-haiku-5.5")
            let direct = Usage.anthropic(["usage": ["input_tokens": 1_000_000, "output_tokens": 1_000_000]], model: "claude-haiku-5-5")
            let unknown = Usage.openAI(["usage": ["prompt_tokens": 10, "completion_tokens": 5]], model: "gpt-x")
            var book = SpendBook()
            let cal = Calendar(identifier: .gregorian)
            let noon = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
            if let routed, let direct, let unknown {
                book.add(routed, kind: .check, on: "2026-12-20"); book.add(routed, kind: .complete, on: "2026-12-20")
                book.add(direct, kind: .check, on: "2026-12-17"); book.add(unknown, kind: .test, on: "2026-12-17")
                book.add(routed, kind: .check, on: "2026-11-30")
            }
            let sum = book.summary(now: noon, calendar: cal)
            check(routed?.cost == 0.00014 && direct?.cost == 0.6 && unknown?.cost == nil && Usage.openAI([:], model: "x") == nil
                  && abs(sum.today.cost - 0.00028) < 1e-9 && sum.today.requests == 2 && abs(sum.month.cost - 0.60028) < 1e-9 && sum.month.unpriced == 1
                  && abs(sum.lastMonth.cost - 0.00014) < 1e-9 && sum.allTime.requests == 5 && sum.since == "2026-11-30"
                  && abs((sum.monthlyRate ?? 0) - 0.60028 / 4 * 30) < 1e-9 && sum.kinds[.check]?.requests == 2 && sum.kinds[.test]?.unpriced == 1
                  && Spend.money(0) == "$0.00" && Spend.money(0.004) == "$0.004" && Spend.money(0.0001) == "<$0.001" && Spend.money(1.239) == "$1.24",
                  "cost: replies are added up per day and kind, a request with no price is counted apart, and the monthly rate is over the days counted")
            // The ChatGPT plan in the cost totals: counted, never charged, and a file from before it still reads.
            var planBook = SpendBook()
            planBook.add(Usage(input: 1_000_000, output: 1_000_000, cost: Usage.listPrice("gpt-6-luna", Usage(input: 1_000_000, output: 1_000_000)), plan: true), kind: .check, on: "2026-12-20")
            planBook.add(Usage(input: 10, output: 5, cost: nil, plan: true), kind: .check, on: "2026-12-20")
            if let routed { planBook.add(routed, kind: .check, on: "2026-12-20") }
            let planSum = planBook.summary(now: noon, calendar: cal)
            let oldFile = Data(#"{"days":{"2026-12-17":{"test":{"requests":19,"input":24462,"output":4117,"cost":0.0045,"unpriced":0}}}}"#.utf8)
            let oldBook = try? JSONDecoder().decode(SpendBook.self, from: oldFile)
            let again = (try? JSONEncoder().encode(planBook)).flatMap { try? JSONDecoder().decode(SpendBook.self, from: $0) }
            check(planSum.month.requests == 3 && planSum.month.planRequests == 2 && abs(planSum.month.planValue - 0.6) < 1e-9
                  && abs(planSum.month.cost - 0.00014) < 1e-9 && planSum.month.unpriced == 0
                  && planSum.month.planLine == "2 requests · worth about $0.60" && sum.month.planLine == nil
                  && oldBook?.days["2026-12-17"]?["test"]?.requests == 19 && oldBook?.days["2026-12-17"]?["test"]?.cost == 0.0045 && again == planBook,
                  "cost: requests on the ChatGPT plan are counted and valued but not charged, and totals saved before still read")
            // The Costs pane: a period taken apart by day, kind, and service and model.
            var costs = SpendBook()
            let paidUse = Usage(input: 1000, output: 100, cost: 0.0002, source: "openrouter:anthropic/claude-haiku-5.5", seconds: 1.0)
            let planUse = Usage(input: 1200, output: 200, cost: 0.0003, plan: true, source: "chatgpt:gpt-6-luna", seconds: 2.0)
            for _ in 0..<3 { costs.add(planUse, kind: .check, on: "2026-12-20") }
            costs.add(planUse, kind: .wording, on: "2026-12-20")
            costs.add(paidUse, kind: .check, on: "2026-12-20"); costs.add(paidUse, kind: .test, on: "2026-12-19")
            costs.add(paidUse, kind: .check, on: "2026-12-12"); costs.add(paidUse, kind: .check, on: "2026-11-30")
            var before = SpendEntry()
            before.add(Usage(input: 500, output: 50, cost: 0.0001))
            costs.days["2026-12-18", default: [:]]["check"] = before
            let today = costs.report(.today, now: noon, calendar: cal), week = costs.report(.week, now: noon, calendar: cal)
            let month = costs.report(.month, now: noon, calendar: cal), noTests = costs.report(.week, tests: false, now: noon, calendar: cal)
            let last = costs.report(.lastMonth, now: noon, calendar: cal), all = costs.report(.all, now: noon, calendar: cal)
            let luna = week.sources.first { $0.id == "chatgpt:gpt-6-luna" }?.entry, haiku = week.sources.first { $0.id.hasPrefix("openrouter:") }?.entry
            check(today.total.requests == 5 && today.total.planRequests == 4 && today.total.paidRequests == 1 && abs(today.total.cost - 0.0002) < 1e-9
                  && abs(today.total.planValue - 0.0012) < 1e-9 && today.days.count == 1 && today.previous.requests == 1
                  && week.days.count == 7 && week.days.first?.id == "2026-12-14" && week.days.last?.id == "2026-12-20" && week.total.requests == 7
                  && week.previous.requests == 1 && noTests.total.requests == 6 && !noTests.kinds.contains { $0.id == "test" }
                  && week.kinds.first?.id == "check" && week.kinds.first?.entry.requests == 5 && week.kinds.contains { $0.id == "wording" && $0.entry.planRequests == 1 }
                  && luna?.requests == 4 && luna?.timed == 4 && abs((luna?.seconds ?? 0) - 8) < 1e-9 && haiku?.requests == 2 && abs((haiku?.cost ?? 0) - 0.0004) < 1e-9
                  && week.sources.contains { $0.id == "" && $0.entry.requests == 1 }
                  && month.days.count == 20 && month.total.requests == 8 && month.previous.requests == 1 && last.days.count == 30 && last.total.requests == 1
                  && all.days.first?.id == "2026-11-30" && all.days.count == 21 && all.total.requests == 9 && all.previous.requests == 0,
                  "costs: a period is taken apart by day, by kind and by service and model, with the period before it, and test runs can be left out")
            let sheet = costs.csv().split(separator: "\n").map(String.init)
            check(sheet.count == 8 && sheet[0].hasPrefix("day,kind,service,model,requests,paid_requests,plan_requests")
                  && sheet.contains("2026-12-20,check,chatgpt,gpt-6-luna,3,0,3,3600,600,0.000000,0.000900,0,6.0,3")
                  && sheet.contains("2026-12-20,check,openrouter,anthropic/claude-haiku-5.5,1,1,0,1000,100,0.000200,0.000000,0,1.0,1")
                  && sheet.contains("2026-12-18,check,,,1,1,0,500,50,0.000100,0.000000,0,0.0,0")
                  && costs.summary(now: noon, calendar: cal).kinds[.check]?.requests == 6
                  && SpendBook.parts("check@openrouter:a/b") == ("check", "openrouter:a/b") && SpendBook.parts("check") == ("check", "")
                  && Spend.sourceName("openrouter:anthropic/claude-haiku-5.5") == ("OpenRouter", "anthropic/claude-haiku-5.5") && Spend.sourceName("").service == "Not recorded"
                  && Spend.fine(0.00014) == "$0.00014" && Spend.fine(0.0042) == "$0.0042" && Spend.fine(0.25) == "$0.25" && Spend.thousands(985_000) == "985k" && Spend.thousands(9800) == "9.8k",
                  "costs: the export has a line per day, kind, service and model, and the menu bar totals still add up by kind")
            let logo = ChatGPTLogo.drawn.boundingRect
            check(logo.minX >= 0 && logo.minY >= 0 && logo.maxX <= 21 && logo.maxY <= 21 && logo.width > 15 && logo.height > 15,
                  "plan: the ChatGPT logo of the sign-in button is drawn whole, inside its square")
            // The ChatGPT plan stepping aside for a paid key: which errors, and which key.
            let keys = ["openrouter": ModelChoice(check: "anthropic/claude-haiku-5.5", chat: ""), "anthropic": ModelChoice(check: "claude-haiku-5-5", chat: "claude-sonnet-5-5")]
            check(PlanFallback.target(keys)?.provider == .openrouter && PlanFallback.target(keys)?.chat == "anthropic/claude-haiku-5.5"
                  && PlanFallback.target(["anthropic": keys["anthropic"]!])?.chat == "claude-sonnet-5-5" && PlanFallback.target(["chatgpt": ModelChoice(check: "gpt-6-luna", chat: "")]) == nil
                  && PlanFallback.reason(AIError.planLimit) == "usage limit reached" && PlanFallback.reason(AIError.signIn) == "sign-in needed"
                  && PlanFallback.reason(AIError.http(503, "")) == "service not available" && PlanFallback.reason(AIError.http(400, "")) == nil,
                  "plan: a paid key steps in when the plan can't answer, and not when the request itself was wrong")
            // Signing in with ChatGPT: the pieces that need no network.
            let authURL = ChatGPTPlan.authorizeURL(clientID: nil, hostID: "urn:uuid:1", redirect: "http://127.0.0.1:1455/auth/callback", state: "s+1", nonce: "n", challenge: "c")
            let authItems = Dictionary(uniqueKeysWithValues: (URLComponents(url: authURL, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            let backURL = ChatGPTPlan.authorizeURL(clientID: "oaiapp_1", hostID: "urn:uuid:1", redirect: "r", state: "s", nonce: "n", challenge: "c", idTokenHint: "t", askAgain: true)
            let backItems = Dictionary(uniqueKeysWithValues: (URLComponents(url: backURL, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            check(ChatGPTPlan.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
                  && authURL.host == "auth.openai.com" && authItems["client_id"] == "dynamic_agent_client" && authItems["agent_name_hint"] == "Emend"
                  && authItems["scope"] == "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
                  && authItems["resource"] == "https://api.openai.com/v1" && authItems["state"] == "s+1" && !authURL.absoluteString.contains("s+1")
                  && authItems["code_challenge_method"] == "S256" && authItems["redirect_uri"] == "http://127.0.0.1:1455/auth/callback"
                  && backItems["client_id"] == "oaiapp_1" && backItems["agent_name_hint"] == nil && backItems["id_token_hint"] == "t" && backItems["prompt"] == "consent",
                  "chatgpt: the sign-in address registers the app the first time and uses its issued ID after that")
            let cb = Loopback.query(ofRequest: "GET /auth/callback?code=abc&state=x%2By&client_id=oaiapp_1 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            check(cb?["code"] == "abc" && cb?["state"] == "x+y" && cb?["client_id"] == "oaiapp_1"
                  && Loopback.query(ofRequest: "GET /favicon.ico HTTP/1.1\r\n\r\n") == nil && Loopback.query(ofRequest: "POST /auth/callback?code=1 HTTP/1.1\r\n\r\n") == nil
                  && Loopback.query(ofRequest: "") == nil,
                  "chatgpt: only the sign-in's own way back is read")
            var stream = ResponseStream()
            for line in ["event: response.output_text.delta", #"data: {"type":"response.output_text.delta","delta":"Hel"}"#, "", #"data: {"type":"response.output_text.delta","delta":"lo"}"#,
                         #"data: {"type":"response.completed","response":{"usage":{"input_tokens":43,"output_tokens":5}}}"#, "data: [DONE]"] { stream.feed(line) }
            var limitStream = ResponseStream()
            limitStream.feed(#"data: {"type":"response.failed","response":{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}}"#)
            var cutStream = ResponseStream()
            cutStream.feed(#"data: {"type":"response.output_text.delta","delta":"Hel"}"#)
            check(stream.text == "Hello" && stream.completed && stream.failure == nil && stream.usage == Usage(input: 43, output: 5, cost: nil, plan: true)
                  && limitStream.failure == "subscription_sharing_usage_limit_exceeded" && !limitStream.completed && !cutStream.completed && cutStream.failure == nil,
                  "chatgpt: a streamed reply is put together, and one that failed or stopped early is told apart")
            check(ChatGPTClient.refusedField("subscription_sharing_unsupported_capability [text.format]", hadSchema: true, hadReasoning: true) == "text"
                  && ChatGPTClient.refusedField("unsupported_value [reasoning.effort]", hadSchema: true, hadReasoning: true) == "reasoning"
                  && ChatGPTClient.refusedField("invalid_request_error", hadSchema: false, hadReasoning: true) == "reasoning"
                  && ChatGPTClient.refusedField("invalid_request_error", hadSchema: false, hadReasoning: false) == nil
                  && ChatGPTPlan.endsSession("invalid_grant") && ChatGPTPlan.endsSession("refresh_token_reused") && !ChatGPTPlan.endsSession("server_error") && !ChatGPTPlan.endsSession("")
                  && ChatGPTPlan.errorCode(["error": ["code": "c", "param": "p", "message": "m"]]) == "c [p]" && ChatGPTPlan.errorCode(["detail": "d"]) == "d"
                  && ChatGPTPlan.defaultModels(from: ["gpt-big", "gpt-6-luna-pro", "gpt-6-luna"])?.check == "gpt-6-luna"
                  && ChatGPTPlan.defaultModels(from: ["gpt-big", "gpt-6-luna"])?.chat == "gpt-big" && ChatGPTPlan.defaultModels(from: []) == nil,
                  "chatgpt: what the route refuses is found from the error, and the small model is picked for checking")
            // The ID token: signed by the service's key, for this app, this attempt, and not expired.
            let keyAttrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
            if let priv = SecKeyCreateRandomKey(keyAttrs as CFDictionary, nil), let pub = SecKeyCopyPublicKey(priv),
               let der = SecKeyCopyExternalRepresentation(pub, nil) as Data?, let (n, e) = rsaNumbers(der) {
                let jwk: [String: Any] = ["kty": "RSA", "kid": "k1", "n": ChatGPTPlan.base64url(n), "e": ChatGPTPlan.base64url(e)]
                func token(_ claims: [String: Any], alg: String = "RS256") -> String {
                    let head = ChatGPTPlan.base64url(try! JSONSerialization.data(withJSONObject: ["alg": alg, "kid": "k1"])) + "."
                        + ChatGPTPlan.base64url(try! JSONSerialization.data(withJSONObject: claims))
                    let sig = SecKeyCreateSignature(priv, .rsaSignatureMessagePKCS1v15SHA256, Data(head.utf8) as CFData, nil) as Data? ?? Data()
                    return head + "." + ChatGPTPlan.base64url(sig)
                }
                let at = Date(timeIntervalSince1970: 1_800_000_000)
                let claims: [String: Any] = ["iss": "https://auth.openai.com", "aud": "oaiapp_1", "sub": "u1", "email": "a@example.com", "exp": 1_800_003_600, "nonce": "n1"]
                func why(_ jwt: String, keys: [[String: Any]]? = nil, client: String = "oaiapp_1", nonce: String = "n1", now: Date = at) -> String {
                    do { _ = try ChatGPTPlan.verify(jwt, keys: keys ?? [jwk], issuer: "https://auth.openai.com", clientID: client, nonce: nonce, now: now); return "ok" }
                    catch { return error.localizedDescription }
                }
                let good = token(claims)
                let who = try? ChatGPTPlan.verify(good, keys: [jwk], issuer: "https://auth.openai.com", clientID: "oaiapp_1", nonce: "n1", now: at)
                var forged = claims; forged["sub"] = "u2"
                let parts = good.split(separator: ".").map(String.init)
                let swapped = parts[0] + "." + ChatGPTPlan.base64url(try! JSONSerialization.data(withJSONObject: forged)) + "." + parts[2]
                var elsewhere = claims; elsewhere["iss"] = "https://example.com"
                check(who?.subject == "u1" && who?.email == "a@example.com"
                      && why(swapped).contains("signature") && why(good, client: "oaiapp_2").contains("another app") && why(good, nonce: "n2").contains("another sign-in")
                      && why(good, now: at.addingTimeInterval(7200)).contains("expired") && why(token(elsewhere)).contains("issuer")
                      && why(token(claims, alg: "none")).contains("doesn't check") && why(parts[0] + "." + parts[1] + ".").contains("signature")
                      && why(good, keys: []).contains("no matching key") && why("not.a.token") != "ok" && why("") != "ok",
                      "chatgpt: an ID token is only believed with the service's signature, for this app and this sign-in attempt")
            } else {
                check(false, "chatgpt: a test key could be made")
            }
            // Underlines in web-based fields: the pieces of text inside the field are placed in the field's text.
            let webText = "I have opened the page: https://example.com/a\nIn any case, it is a test" as NSString
            let placed = WebText.place(["I have opened the page: ", "https://example.com/a", "Send", " In any case, it is ", "a", " test"], in: webText)
            check(placed.count == 6 && placed[0]?.range == NSRange(location: 0, length: 24) && placed[1]?.range == NSRange(location: 24, length: 21)
                  && placed[2] == nil && placed[3] == WebText.Place(range: NSRange(location: 46, length: 18), skip: 1)
                  && placed[4]?.range == NSRange(location: 65, length: 1) && placed[5]?.range == NSRange(location: 66, length: 5)
                  && WebText.place(["zz", "a"], in: "the cat sat" as NSString) == [nil, nil],
                  "web text: pieces of a field are placed in its text in order, and a label that isn't in it is skipped")
            // "Accept all" as one edit: fixes across plain words are joined, not across a mention, a link or a line.
            let many = "He go their every day, and @ana have a dog.\nShe go too"
            let at = { (w: String, r: String) -> Issue in Issue(range: (many as NSString).range(of: w), kind: .grammar, original: w, replacement: r, explanation: "") }
            let groups = ChatRules.joined([at("have", "has"), at("their", "there"), at("go their", "goes there"), at("She go", "She goes")].filter { $0.original != "go their" } + [at("go", "goes")], in: many)
            check(groups.count == 3 && groups[0].edit.original == "go their" && groups[0].edit.replacement == "goes there" && groups[0].parts.count == 2
                  && groups[1].edit.original == "have" && groups[2].edit.replacement == "She goes"
                  && GrammarService.applyAll(groups.map(\.edit), to: many) == "He goes there every day, and @ana has a dog.\nShe goes too",
                  "accept: fixes next to each other go in as one edit, but not across a mention or a line break")
            // The field is read again while accepted fixes are typed in: what is left is worked out from the text as it was.
            let was = "He go their every day and she have a dog."
            let accepting = Checker()
            accepting.load(was)
            accepting.seed(sentence: was, corrected: "He goes there every day and she has a dog.")
            if let their = accepting.issues.first(where: { $0.original == "their" }) {
                let now = was.replacingOccurrences(of: "their", with: "there")
                accepting.load(now)
                accepting.didAccept([their], in: was)
                accepting.load(now)
                check(accepting.isChecked(now) && accepting.issues.contains { $0.replacement == "goes" } && accepting.issues.contains { $0.replacement == "has" },
                      "accept: the fixes that are left stay when the field was read before the accept was recorded")
            } else { check(false, "accept: the fixes that are left stay when the field was read before the accept was recorded") }
            let other = live("Can you please send me the fiel before the meeting", "Can you please send me the file before the meeting")
            check(other.contains { $0.original == "fiel" && $0.replacement == "file" }, "chat live: the model's word beats a spell checker guess that is a different word")
            WordDiff.language = saved
        }
        let listItems = TextTools.punctuation(TextTools.sentences("- buy milk and eggs today\n1. call the bank about it"), skip: { _ in false })
        check(!listItems.contains { $0.replacement.hasSuffix(".") }, "list items don't need a full stop")
        check(TextTools.punctuation(TextTools.sentences("I bought a new iPhone"), skip: { _ in false }).allSatisfy { $0.original != "iPhone" || $0.replacement == "iPhone." }, "brand casing untouched")

        check(pis.first { $0.original == "soon" }?.kind == .punctuation && pis.first { $0.original == "we" }?.kind == .capitalization, "punctuation and capitalization have their own type")
        check(CheckPrompt.system(.init(languageName: "English", tone: .natural, strictness: .standard, toneCheck: false)).contains("\"punctuation\":"), "prompt explains punctuation type")

        // Next-word suggestions
        check(Autocomplete.clean("\"quick brown fox\"\nmore", after: "The ", length: .phrase) == "quick brown fox", "suggestion: strips quotes and extra lines")
        check(Autocomplete.clean(" for your help", after: "Thanks ", length: .phrase) == "for your help", "suggestion: no double space")
        check(Autocomplete.groundedPrefix(" is scheduled for Tuesday.", in: "the meeting") == " is scheduled", "suggestion: keeps the grounded part")
        check(Autocomplete.groundedPrefix(" with Sarah", in: "I met") == "", "suggestion: too little left")
        func rule(_ t: String) -> [String] { LocalRules.find(t, languageCode: "en_US", includeConciseness: true).map { "\($0.original)→\($0.replacement)" } }
        check(rule("I saw the the cat.") == ["the the→the"], "rules: doubled word")
        check(rule("She had had enough.").isEmpty, "rules: real double word kept")
        check(rule("It was a apple and an book.") == ["a apple→an apple", "an book→a book"], "rules: a/an")
        check(rule("We waited an hour for a user at a university.").isEmpty, "rules: a/an by sound")
        check(rule("It was an unimportant detail.").isEmpty, "rules: an unimportant")
        check(rule("I could of gone.") == ["could of→could have"], "rules: could of")
        check(rule("It is better then that.") == ["better then→better than"], "rules: then/than")
        check(rule("We'll talk later then.").isEmpty, "rules: later then kept")
        check(rule("Yesterday i went home and i'm tired.") == ["i→I", "i'm→I'm"], "rules: lowercase i")
        check(rule("See i.e. this.").isEmpty, "rules: i.e. kept")
        check(rule("Thanks , see you.") == ["Thanks ,→Thanks,"], "rules: space before comma")
        check(rule("Thanks,see you.") == ["Thanks,see→Thanks, see"], "rules: space after comma")
        check(rule("Costs 1,000 dollars.").isEmpty, "rules: numbers untouched")
        check(rule("However we left early.") == ["However→However,"], "rules: intro comma")
        check(rule("As a result of the storm we left.").isEmpty, "rules: intro phrase with of kept")
        check(rule("In order to win, train.") == ["In order to→To"], "rules: wordy, keeps case")
        check(rule("Its a good day.") == ["Its a→It's a"], "rules: its/it's")
        check(rule("Their is a cat.") == ["Their is→There is"], "rules: their is")
        check(rule("Visit https://a.com/the the page").isEmpty, "rules: links skipped")
        check(rule("Ok.  Next one.") == [".  →. "], "rules: double space")
        check(Autocomplete.clean(" ask them", after: "How they did it. Let's ask", length: .phrase) == " them", "suggestion: drops a repeated last word")
        check(Autocomplete.clean("ask them.", after: "How they did it. Let's ask ", length: .phrase) == "them.", "suggestion: drops a repeated word after a space")
        check(Autocomplete.clean("Let's ask them", after: "How they did it. Let's ask", length: .phrase) == " them", "suggestion: drops repeated words")
        check(Autocomplete.clean(" had been", after: "She had", length: .phrase) == " had been", "suggestion: keeps a real double word")
        check(Autocomplete.clean(" ask", after: "Let's ask", length: .phrase) == "", "suggestion: pure echo is dropped")
        check(Autocomplete.clean("See you soon", after: "Thanks.", length: .phrase) == " See you soon", "suggestion: space after punctuation")
        check(Autocomplete.clean("s for the help", after: "Thank", length: .phrase) == "s for the help", "suggestion: finishes a word")
        check(Autocomplete.clean("file organization", after: "help with the", length: .phrase) == " file organization", "suggestion: adds missing space")
        check(Autocomplete.clean("model.", after: "AI m", length: .phrase) == "odel.", "suggestion: whole word sent for a half-typed word")
        check(Autocomplete.clean(" model", after: "AI m", length: .phrase) == "odel", "suggestion: whole word with a space")
        check(Autocomplete.clean("Update", after: "Thanks for the upd", length: .phrase) == "ate", "suggestion: whole word, other case")
        check(Autocomplete.clean(" amazing", after: "I am", length: .phrase) == " amazing", "suggestion: next word that starts like the last one")
        check(Autocomplete.clean("odel for text", after: "AI m", length: .phrase) == "odel for text", "suggestion: correct rest of word untouched")
        check(Autocomplete.clean("I wanted to say thanks", after: "I wanted to say", length: .phrase) == " thanks", "suggestion: drops repeated text")
        check(Autocomplete.clean("   ", after: "Hello there", length: .phrase).isEmpty, "suggestion: blank reply is nothing")
        check(Autocomplete.clean("email.", after: "with limited access to", length: .phrase) == " email.", "suggestion: space between two whole words")
        check(Autocomplete.clean("ly.", after: "Sorry for the late rep", length: .phrase) == "ly.", "suggestion: finishes a word that's also a word")
        check(Autocomplete.pick(#"{"completion":" file","confidence":5}"#, after: "Please find the attached invo", length: .phrase).isEmpty, "suggestion: half word must finish as a real word")
        check(Autocomplete.partialWord("the attached invo") == "invo" && Autocomplete.partialWord("Let's ") == "" && Autocomplete.partialWord("don't") == "don't", "suggestion: partial word")
        check(Autocomplete.localWordSuggestion(before: "attached invo", completions: ["invoice", "invoices"]) == "ice"
              && Autocomplete.localWordSuggestion(before: "Let's ask", completions: ["asking"]) == nil, "suggestion: instant word finish only for non-words")
        check(WritingKind.detect(bundleID: "com.tinyspeck.slackmacgap", app: "Slack", window: nil) == .chat
              && WritingKind.detect(bundleID: "com.apple.Safari", app: "Safari", window: "Inbox (3) - Gmail") == .email
              && WritingKind.detect(bundleID: "com.apple.mail", app: "Mail", window: nil) == .email, "suggestion: writing kind")
        check(Autocomplete.healPart("the attached invo") == " invo" && Autocomplete.healPart("Looking forward to ") == " " && Autocomplete.healPart("questions,") == "", "suggestion: heal part")
        check(Autocomplete.pickLocal([.init(text: " invoice", p: 0.9), .init(text: " for", p: 0.8), .init(text: " the", p: 0.7)], heal: " invo", before: "attached invo", length: .phrase) == "ice"
              && Autocomplete.pickLocal([.init(text: " long", p: 0.9), .init(text: ".", p: 0.8)], heal: "", before: "taking too", length: .phrase) == " long."
              && Autocomplete.pickLocal([.init(text: " the", p: 0.2)], heal: "", before: "go over", length: .phrase) == "", "suggestion: local pick cuts at sure whole words")
        check(Autocomplete.shouldStop("ice.", length: .phrase) && Autocomplete.shouldStop("hearing ", length: .word) && !Autocomplete.shouldStop("hear", length: .word), "suggestion: stop rules")
        check(Autocomplete.looksLikeList("Groceries: eggs, milk, bread,") && !Autocomplete.looksLikeList("If you have any questions, please let me know, and")
              && !Autocomplete.worthSuggesting("We need eggs, milk, bread, and"), "suggestion: lists skipped")
        check(CheckPrompt.verifiedKind(.spelling, original: "waiting for", replacement: "looking forward to") == .clarity
              && CheckPrompt.verifiedKind(.spelling, original: "recieve", replacement: "receive") == .spelling
              && CheckPrompt.verifiedKind(.spelling, original: "then", replacement: "than") == .grammar
              && CheckPrompt.verifiedKind(.grammar, original: "a", replacement: "an") == .grammar
              && CheckPrompt.verifiedKind(.spelling, original: "alot", replacement: "a lot") == .spelling
              && CheckPrompt.verifiedKind(.grammar, original: "could of", replacement: "could have") == .grammar
              && CheckPrompt.verifiedKind(.grammar, original: "help", replacement: "assistance") == .clarity, "check: kind matches the change")
        do {
            let txt = "They're waiting for to get into the better place. Love to see how they improveing."
            let reply = #"{"issues":[{"sentence":1,"kind":"grammar","original":"They're waiting for to get into the better place","replacement":"They're waiting to get into a better place.","explanation":""},{"sentence":2,"kind":"grammar","original":"Love to see how they improveing","replacement":"Love to see how they're improving.","explanation":""}]}"#
            let ss = TextTools.sentences(txt)
            let parsed = CheckPrompt.parse(reply, sentences: [1: ss[0].text, 2: ss[1].text]) ?? [:]
            let all = parsed.values.flatMap { $0 }
            check(!all.isEmpty && all.allSatisfy { !$0.replacement.hasSuffix(".") || $0.original.hasSuffix(".") }, "check: no second full stop from a sentence copied without one")
            let ns = txt as NSString
            let doubled = Issue(range: ns.range(of: "improveing"), kind: .spelling, original: "improveing", replacement: "improving.", explanation: "")
            check(TextTools.withoutDoubledPunctuation(doubled, in: ns)?.replacement == "improving", "check: fix doesn't add punctuation that's there")
            let onlyDot = Issue(range: ns.range(of: "place"), kind: .punctuation, original: "place", replacement: "place.", explanation: "")
            check(TextTools.withoutDoubledPunctuation(onlyDot, in: ns) == nil, "check: full stop already there is no issue")
            let needed = Issue(range: NSRange(location: 0, length: 4), kind: .punctuation, original: "soon", replacement: "soon.", explanation: "")
            check(TextTools.withoutDoubledPunctuation(needed, in: "soon" as NSString) != nil, "check: missing full stop still flagged")
        }
        do {
            func fix(_ a: String, _ b: String) -> String { EvalSet.apply(CorrectPrompt.issues(from: a, to: b), to: a) }
            check(fix("I has a apple and it are red.", "I have an apple and it is red.") == "I have an apple and it is red."
                  && CorrectPrompt.issues(from: "I has a apple and it are red.", to: "I have an apple and it is red.").count == 3, "engine: each changed word is its own fix")
            check(CorrectPrompt.issues(from: "John is dead.", to: "John is deceased.").isEmpty
                  && CorrectPrompt.issues(from: "John died.", to: "The person died.").isEmpty, "engine: a correct word is never swapped for another")
            check(CorrectPrompt.issues(from: "The meeting went well and we agreed on next steps.", to: "Our discussion was productive, with a clear plan for what follows.").isEmpty, "engine: a rewrite is not a correction")
            check(fix("I seen that movie last week.", "I saw that movie last week.") == "I saw that movie last week."
                  && fix("She is married with a doctor.", "She is married to a doctor.") == "She is married to a doctor."
                  && fix("If I would have known, I would have come.", "If I had known, I would have come.") == "If I had known, I would have come.", "engine: verb forms and small grammar words")
            check(fix("He explained me the problem.", "He explained the problem to me.") == "He explained the problem to me."
                  && fix("John has been passed away.", "John has passed away.") == "John has passed away.", "engine: moved and removed words")
            check(CorrectPrompt.issues(from: "ok see you at 5", to: "OK see you at 5.").isEmpty
                  && CorrectPrompt.issues(from: "Be there soon.", to: "Be there soon").isEmpty
                  && CorrectPrompt.issues(from: "Hi Sam,", to: "Hi Sam").isEmpty
                  && CorrectPrompt.issues(from: "She said that that was fine.", to: "She said that was fine.").isEmpty, "engine: style choices and real doubles left alone")
            check(CorrectPrompt.kind(of: "recieve", to: "receive") == .spelling && CorrectPrompt.kind(of: "monday", to: "Monday") == .capitalization
                  && CorrectPrompt.kind(of: "However", to: "However,") == .punctuation && CorrectPrompt.kind(of: "has", to: "have") == .grammar
                  && CorrectPrompt.kind(of: "dead", to: "deceased") == nil, "engine: kind comes from the change itself")
            let reply = #"{"sentences":[{"id":1,"text":"She doesn't like coffee."},{"id":2,"text":"John died."}]}"#
            let parsed = CorrectPrompt.parse(reply, sentences: [1: "She don't like coffee.", 2: "John died.", 3: "Left out."]) ?? [:]
            check(parsed[1]?.count == 1 && parsed[2]?.isEmpty == true && parsed[3]?.isEmpty == true, "engine: reply parsed, untouched sentences are clean")
            check(LocalModel.catalog.first { $0.id == "llama32-1b" }?.checksGrammar == false
                  && LocalModel.catalog.first { $0.id == "gemma4-e2b" }?.checksGrammar == true, "engine: 1B models don't check grammar")
        }
        do {
            let c = Checker()
            let before = "She don't like coffee and I seen it yesterday."
            c.textChanged(before, cursor: nil)
            c.seed(sentence: before, corrected: "She doesn't like coffee and I saw it yesterday.")
            let ai = c.issues.filter { $0.replacement == "doesn't" || $0.replacement == "saw" }
            check(ai.count == 2, "memory: two fixes found")
            if let first = ai.first(where: { $0.replacement == "doesn't" }) {
                check(c.sentenceFixes(for: first).issues.count >= 2, "memory: the card gets every fix in the sentence")
                c.didAccept([first])
                let after = "She doesn't like coffee and I saw it yesterday."
                let mid = "She doesn't like coffee and I seen it yesterday."
                c.textChanged(mid, cursor: nil)
                let left = c.issues.filter { $0.replacement == "saw" }
                check(c.isChecked(mid) && left.count == 1 && (mid as NSString).substring(with: left[0].range) == "seen", "memory: after one accept the other fix moves with the text, no new request")
                c.didAccept(left)
                c.textChanged(after, cursor: nil)
                check(c.isChecked(after) && !c.issues.contains { $0.kind == .grammar }, "memory: a fully fixed sentence stays quiet")
            }
        }
        check(Autocomplete.cap(" hearing from you soon.", words: 2) == " hearing from" && Autocomplete.cap("ate on the plan", words: 1) == "ate"
              && Autocomplete.cap(" questions.", words: 4) == " questions.", "suggestion: longest suggestion in words")
        if let fix = Autocomplete.spellingFix("I will recieve ") {
            check(fix.fix == "receive" && ("I will recieve " as NSString).substring(with: fix.range) == "recieve", "suggestion: offers the spelling of the word before the cursor")
        } else { check(false, "suggestion: offers the spelling of the word before the cursor") }
        check(Autocomplete.spellingFix("I will recieve") == nil && Autocomplete.spellingFix("I will receive ") == nil && Autocomplete.spellingFix("Hi Priya ") == nil, "suggestion: no spelling offer while typing, for right words or names")
        do {
            var ctx = Autocomplete.Context(app: "Slack", window: "launch", field: nil, after: "")
            ctx.screen = "Priya 6:47 PM\nIs the release build ready for QA yet?"
            ctx.instructions = "Keep it short."
            let req = Autocomplete.request(before: "Not yet. I'll let you know", context: ctx, length: .phrase, tone: .natural, language: "English (US)")
            check(req.contains("Is the release build ready") && req.contains("Keep it short.") && req.contains("⟦CURSOR⟧"), "suggestion: request carries screen context and app instructions")
        }
        do {
            let mail = "Thanks, I will recieve it tomorrow.\n\nOn Mon, 3 Nov 2026 at 10:12, Sam Lee <sam@example.com> wrote:\n> Their is a problem with the the invoice.\n> Can you check?"
            let q = TextTools.quoteStart(mail)
            check(q != nil && (mail as NSString).substring(from: q!).hasPrefix("On Mon"), "quoted: finds where the quoted email starts")
            check(TextTools.quoteStart("On Monday we wrote: nothing.\nSecond line here.") == nil && TextTools.quoteStart("Just a normal note.\nWith two lines.") == nil, "quoted: ordinary text has no quote")
            check(TextTools.quoteStart("My reply.\n\nFrom: Sam Lee\nSent: Monday\nTo: Me\nSubject: Hi\n\nOld text") != nil
                  && TextTools.quoteStart("Reply here\n> quoted one\n> quoted two") != nil, "quoted: Outlook header and > lines")
            let fixes = GrammarService.merge(ai: [], in: mail, language: WritingLanguage.all[0], quote: q ?? .max)
            check(fixes.contains { $0.original == "recieve" } && !fixes.contains { $0.original.lowercased().hasPrefix("their") || $0.original == "the the" }, "quoted: the reply is checked, the quoted part is not")
            let txt = "I has a apple."
            let two = [Issue(range: NSRange(location: 2, length: 3), kind: .grammar, original: "has", replacement: "have", explanation: ""),
                       Issue(range: NSRange(location: 6, length: 1), kind: .grammar, original: "a", replacement: "an", explanation: "")]
            check(GrammarService.applyAll(two, to: txt) == "I have an apple." && GrammarService.apply(two[0], to: txt) == "I have a apple.", "editor: fixes apply to its text")
            check(ChatModel.alternatives(from: "1. glad\n- happy\n• pleased\n\"delighted\"\nglad") == ["glad", "happy", "pleased", "delighted"], "alternatives: list cleaned up")
        }
        do {
            check(Vault.roundTrip("I recieve → receive, private words") == "I recieve → receive, private words", "vault: text is sealed and opens again")
            let g = Issue(range: NSRange(location: 0, length: 3), kind: .grammar, original: "has", replacement: "have", explanation: "")
            let long = Issue(range: NSRange(location: 0, length: 60), kind: .clarity, original: "The meeting that we had yesterday was a meeting where many things were discussed.", replacement: "x", explanation: "")
            let short = Issue(range: NSRange(location: 0, length: 11), kind: .clarity, original: "in order to", replacement: "to", explanation: "")
            check(FixCategory.of(g) == .grammar && FixCategory.of(long) == .structure && FixCategory.of(short) == .wording
                  && FixCategory.of(Issue(range: NSRange(location: 0, length: 1), kind: .punctuation, original: "a", replacement: "a.", explanation: "")) == .spelling, "stats: fixes sort into topics")
            let old = Data(#"{"words":12,"found":{"grammar":2},"fixed":{"grammar":1},"dismissed":0,"rewrites":1,"mistakes":{},"apps":{"Mail":12}}"#.utf8)
            let day = try? JSONDecoder().decode(DayStats.self, from: old)
            check(day?.words == 12 && day?.categories.isEmpty == true && day?.apps["Mail"] == 12, "stats: older files still load")
            let sn = [Snippet(code: ";sig", text: "Best regards,\nJaied")]
            check(Autocomplete.snippetMatch("Thanks. ;sig", sn)?.text == "Best regards,\nJaied" && Autocomplete.snippetMatch("ba;sig", sn) == nil
                  && Autocomplete.snippetMatch(";sig", sn)?.range == NSRange(location: 0, length: 4), "snippets: code at a word start is matched")
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("inkwell-paths-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: tmp.appendingPathComponent("Documents"), withIntermediateDirectories: true)
            try? FileManager.default.createDirectory(at: tmp.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
            try? Data().write(to: tmp.appendingPathComponent("notes.txt"))
            let base = tmp.path + "/"
            check(Autocomplete.pathCompletion("open " + base + "Docu") == "ments/" && Autocomplete.pathCompletion("open " + base + "no") == "tes.txt"
                  && Autocomplete.pathCompletion("open " + base + "Do") == nil && Autocomplete.pathCompletion("see " + base + "zzz") == nil
                  && Autocomplete.pathCompletion("no path here") == nil, "paths: names are finished from the disk, only when unambiguous")
            try? FileManager.default.removeItem(at: tmp)
            WritingMemory.shared.seedForTest(["Thanks for the quick turnaround on the invoice.", "Let's catch up after the design review tomorrow.", "The weather was lovely all weekend."])
            check(WritingMemory.shared.similar(to: "Thanks for the invoice turnaround", force: true).first == "Thanks for the quick turnaround on the invoice."
                  && WritingMemory.shared.similar(to: "Something unrelated entirely here", force: true).isEmpty, "memory: finds the user's similar sentences")
            WritingMemory.shared.seedForTest([])
            var ctx = Autocomplete.Context(app: "Mail", window: nil, field: nil, after: "")
            ctx.memory = ["Thanks for the quick turnaround."]; ctx.clipboard = "Invoice 2291"
            let req = Autocomplete.request(before: "Thanks for the", context: ctx, length: .phrase, tone: .natural, language: "English (US)")
            check(req.contains("quick turnaround") && req.contains("Invoice 2291"), "suggestion: request carries writing memory and clipboard")
            check(CorrectPrompt.system(languageName: "English (UK)", preferences: "Use British spelling.").contains("Use British spelling."), "engine: standing instructions reach the grammar prompt")
        }
        check(AppSettings.importData(Data("not a plist".utf8)) == nil
              && AppSettings.importData((try? PropertyListSerialization.data(fromPropertyList: ["other": 1], format: .xml, options: 0)) ?? Data()) == nil, "backup: only Emend settings files are imported")
        do {
            Autocomplete.configureExtraKey(.leftShift, custom: .default)
            let shift = Autocomplete.extraKey == 56 && Autocomplete.extraIsModifier
            Autocomplete.configureExtraKey(.custom, custom: Shortcut(keyCode: 50, modifiers: UInt32(4096), key: "`"))
            let custom = Autocomplete.extraKey == 50 && !Autocomplete.extraIsModifier && Autocomplete.extraMods == CGEventFlags.maskControl.rawValue
            // A modifier as the accept key fires only when tapped alone while a suggestion shows.
            Autocomplete.configureExtraKey(.leftShift, custom: .default)
            Autocomplete.ghostVisible = true
            _ = Autocomplete.modifierTapped(code: 56, down: true)
            let alone = Autocomplete.modifierTapped(code: 56, down: false)
            _ = Autocomplete.modifierTapped(code: 56, down: true)
            Autocomplete.modifierArmed = false                       // what the tap does when a letter is typed
            let withLetter = Autocomplete.modifierTapped(code: 56, down: false)
            _ = Autocomplete.modifierTapped(code: 58, down: true)     // a different modifier
            let otherKey = Autocomplete.modifierTapped(code: 58, down: false)
            Autocomplete.ghostVisible = false
            _ = Autocomplete.modifierTapped(code: 56, down: true)
            let noGhost = Autocomplete.modifierTapped(code: 56, down: false)
            check(alone && !withLetter && !otherKey && !noGhost, "suggestion: Shift accepts only when tapped on its own")
            Autocomplete.configureExtraKey(.none, custom: .default)
            check(shift && custom && Autocomplete.extraKey == -1, "suggestion: extra accept key is set up for the keyboard tap")
            let s = AppSettings.shared
            check(AppSettings.siteKey("WWW.Docs.Google.com") == "docs.google.com" && s.siteValue(["google.com": "formal"], host: "docs.google.com") == "formal"
                  && s.siteValue(["google.com": "formal"], host: "notgoogle.com") == nil && s.siteValue(["google.com": "x"], host: nil) == nil, "sites: a setting covers the site and its subdomains only")
            check(StatsRange.allCases.map(\.label) == ["Today", "7 days", "30 days", "All time"], "stats: all time is a range")
            var old = DayStats(); old.words = 500
            var recent = DayStats(); recent.words = 20
            let kept = Stats.shared.days
            Stats.shared.preview([Stats.key(Date().addingTimeInterval(-400 * 86_400)): old, Stats.key(Date()): recent])
            let all = Stats.shared.summary(.all).total.words, month = Stats.shared.summary(.month).total.words
            Stats.shared.preview(kept)
            check(all == 520 && month == 20, "stats: all time counts every day ever recorded")
        }
        do {
            let en = WritingLanguage.all.first { $0.code == "en-US" } ?? WritingLanguage.all[0]
            if let es = WritingLanguage.all.first(where: { $0.code.hasPrefix("es") }) {
                let f = Autocomplete.foreignWord("Could you pass me the cuchara ", main: en, other: es)
                check(f?.word == "cuchara" && Autocomplete.foreignWord("Could you pass me the spoon ", main: en, other: es) == nil
                      && Autocomplete.foreignWord("Could you pass me the cuchara", main: en, other: es) == nil
                      && Autocomplete.foreignWord("Hola Pedro ", main: en, other: es) == nil, "other language: a foreign word is spotted, English words and names are not")
            }
            check(FixHistory.sortSchema["required"] as? [String] == ["topic"] && AIPurpose.explain.isFast && !AIPurpose.chat.isFast, "models: explanations use the fast model")
        }
        check(FieldButtonController.origin(for: CGRect(x: 100, y: 200, width: 600, height: 300)) == CGPoint(x: 668, y: 205)
              && FieldButtonController.origin(for: CGRect(x: 0, y: 0, width: 120, height: 300)) == nil
              && FieldButtonController.origin(for: CGRect(x: 0, y: 0, width: 600, height: 22)) == nil, "button: sits in the field's corner, not in fields too small for it")
        do {
            let codes = WritingLanguage.all.map(\.code)
            check(Set(codes).count == codes.count && codes.count >= 60 && Set(codes.map { String($0.split(separator: "-")[0]) }).count >= 36
                  && WritingLanguage.all.contains { $0.code == "de-CH" } && WritingLanguage.all.contains { $0.code == "es" }, "languages: 36 or more, with regional types, old codes kept")
            let ja = CorrectPrompt.spacelessIssues(from: "私は昨日学校に行きます。", to: "私は昨日学校に行きました。")
            check(EvalSet.apply(ja, to: "私は昨日学校に行きます。") == "私は昨日学校に行きました。" && !ja.isEmpty
                  && CorrectPrompt.spacelessIssues(from: "谢谢你的帮助。", to: "谢谢你的帮助。").isEmpty
                  && CorrectPrompt.spacelessIssues(from: "我昨天去学校了了。", to: "今天天气非常好我们出去玩吧。").isEmpty, "languages: Chinese and Japanese changes are found by character")
            check(TextTools.spelling("Dobrý deň, ako sa máte?", language: "", ignored: []).isEmpty
                  && WritingLanguage.all.first { $0.code == "zh-Hans" }?.isSpaceless == true && WritingLanguage.all.first { $0.code == "de" }?.isSpaceless == false, "languages: no dictionary means no spelling flags")
        }
        do {
            let v = "I am very happy today, well-known or not."
            func sel(_ w: String) -> NSRange { (v as NSString).range(of: w) }
            check(Synonyms.singleWord(in: v, selection: sel("happy")) == "happy" && Synonyms.singleWord(in: v, selection: sel("well-known")) == "well-known"
                  && Synonyms.singleWord(in: v, selection: sel("very happy")) == nil && Synonyms.singleWord(in: v, selection: sel("app")) == nil
                  && Synonyms.singleWord(in: v, selection: sel("am")) == nil && Synonyms.singleWord(in: v, selection: sel("today,")) == nil, "synonyms: only one whole word is looked up")
            let reply = #"{"senses":[{"meaning":"Feeling pleasure","synonyms":["glad","Happy","pleased","glad","delighted."]},{"meaning":"Lucky","synonyms":["fortunate"]},{"meaning":"Empty","synonyms":[]}]}"#
            let senses = Synonyms.parse(reply, word: "Happy") ?? []
            check(senses.count == 2 && senses[0].synonyms == ["Glad", "Pleased", "Delighted"] && senses[1].synonyms == ["Fortunate"], "synonyms: reply cleaned, the word itself and repeats dropped, capital kept")
            check(Synonyms.parse(#"{"senses":[]}"#, word: "the")?.isEmpty == true && Synonyms.parse("nonsense", word: "x") == nil, "synonyms: none is a valid answer")
            let more = Synonyms.parse(#"{"senses":[{"meaning":"Lucky","synonyms":["fortunate","glad","lucky"]}]}"#, word: "happy", alreadyGiven: ["glad", "pleased"]) ?? []
            check(more.first?.synonyms == ["fortunate", "lucky"], "synonyms: later meanings don't repeat words already shown")
            check(Synonyms.system(languageName: "English (US)").contains("ONE group") && Synonyms.system(languageName: "English (US)", after: "Feeling pleasure").contains("TWO other"), "synonyms: two-step prompt")
        }
        check(Autocomplete.firstWord(of: " quick brown") == " quick" && Autocomplete.firstWord(of: "s, then") == "s,", "suggestion: first word")
        check(Autocomplete.worthSuggesting("Hello, I am writing") && !Autocomplete.worthSuggesting("Hi") && !Autocomplete.worthSuggesting("Some text here\n"), "suggestion: when to suggest")
        check(!Autocomplete.worthSuggesting("That went well. ") && !Autocomplete.worthSuggesting("That went well. We"), "suggestion: not at a new sentence")
        check(Autocomplete.worthSuggesting("That went well. We should") && Autocomplete.worthSuggesting("Thanks for the upd"), "suggestion: mid-sentence and mid-word")
        check(Autocomplete.pick(#"{"completion":" questions.","confidence":5}"#, after: "Let me know if you have any", length: .phrase) == " questions.", "suggestion: confident reply kept")
        check(Autocomplete.pick(#"{"completion":" the report","confidence":2}"#, after: "Please send me", length: .phrase).isEmpty, "suggestion: unsure reply dropped")
        check(Autocomplete.pick(#"{"completion":" review of the document.","confidence":4}"#, after: "Thanks for your help with the", length: .phrase).isEmpty
              && Autocomplete.pick(#"{"completion":" hearing from you.","confidence":4}"#, after: "Looking forward to", length: .phrase) == " hearing from you.", "suggestion: long guesses need high confidence")
        check(!Autocomplete.isGrounded(" on March 14", in: "Let's meet") && !Autocomplete.isGrounded(" with Sarah", in: "I spoke"), "suggestion: invented dates and names dropped")
        check(Autocomplete.isGrounded(" with Sarah tomorrow", in: "Sarah said she'd call. I'll meet") && Autocomplete.isGrounded(" questions.", in: "Any"), "suggestion: grounded text kept")
        // Card text
        let ci = Checker.addContext(Issue(range: NSRange(location: 2, length: 3), kind: .grammar, original: "has", replacement: "have", explanation: ""), in: "I has a apple and it are red." as NSString)
        check(ci.before == "I " && ci.after.hasPrefix(" a apple"), "card: words around the issue")
        let segs = WordDiff.segments(from: "The meeting that we had was long.", to: "Our meeting was long.")
        check(segs.first?.kind == .removed && segs.contains { $0.kind == .added && $0.text == "Our" } && segs.last?.text == "was long.", "card: rewrite diff")
        check(CheckPrompt.parse(#"{"issues":[{"sentence":1,"kind":"clarity","original":"Thanks for your help.","replacement":"Thanks for your assistance.","explanation":"x"}]}"#, sentences: [1: "Thanks for your help."])?[1]?.isEmpty == true, "synonym swap dropped")

        // Custom tones
        let old = try? JSONDecoder().decode(Tone.self, from: Data("\"professional\"".utf8))
        check(old == .professional && old?.label == "Professional", "tones saved before custom tones still load")
        let savedCustom = ToneRegistry.custom
        ToneRegistry.custom = [CustomTone(id: "custom-test", name: "Pirate", guidance: "Talk like a pirate.", symbol: "flame")]
        let pirate = Tone(id: "custom-test")
        check(pirate.label == "Pirate" && pirate.guidance == "Talk like a pirate." && Tone.allCases.contains(pirate), "custom tone resolves name and guidance")
        check(CheckPrompt.system(.init(languageName: "English", tone: pirate, strictness: .standard, toneCheck: false)).contains("Pirate. Talk like a pirate."), "custom tone reaches the prompt")
        check((try? JSONEncoder().encode(pirate)).map { String(decoding: $0, as: UTF8.self) } == "\"custom-test\"", "tone encodes as its id")
        ToneRegistry.custom = []
        check(!pirate.exists && pirate.label == "Natural", "deleted custom tone falls back to Natural")
        ToneRegistry.custom = savedCustom

        // Word diff: whole-sentence "grammar" fixes become word fixes, big rewrites become clarity
        let ch = WordDiff.changes(from: "I has a apple and it are red.", to: "I have an apple and it is red.")
        check(ch.map(\.original) == ["has a", "are"] && ch.map(\.replacement) == ["have an", "is"], "word diff finds changed words (got \(ch.map(\.original)))")
        let split = CheckPrompt.parse(#"{"issues":[{"sentence":1,"kind":"grammar","original":"I has a apple and it are red.","replacement":"I have an apple and it is red.","explanation":"x"}]}"#, sentences: [1: "I has a apple and it are red."])
        check(split?[1]?.count == 2 && split?[1]?.first?.original == "has a" && split?[1]?.first?.location == 2, "long grammar fix is split into word fixes")
        let big = CheckPrompt.parse(#"{"issues":[{"sentence":1,"kind":"grammar","original":"The meeting that we had was a meeting where things were discussed by us.","replacement":"We discussed several things in the meeting.","explanation":"x"}]}"#, sentences: [1: "The meeting that we had was a meeting where things were discussed by us."])
        check(big?[1]?.count == 1 && big?[1]?.first?.kind == .clarity, "big rewrite becomes a clarity suggestion")

        // Phase 3: tone check prompt, stats
        let sys3 = CheckPrompt.system(.init(languageName: "English (US)", tone: .friendly, strictness: .standard, toneCheck: true))
        check(sys3.contains("\"tone\": the sentence doesn't fit") && !sys3.contains("Never use the kind"), "tone check adds the tone kind")
        check(Stats.wordCount("Hello, big world!") == 3 && Stats.wordCount("") == 0, "word count")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("inkwell-selftest-\(UUID().uuidString).json")
        let st = Stats(file: tmp)
        if AppSettings.shared.collectStats {
            st.wordsWritten(12, app: "Notes")
            st.fixed(Issue(range: NSRange(location: 0, length: 3), kind: .spelling, original: "teh", replacement: "the", explanation: ""))
            st.found(.spelling); st.found(.grammar)
            let sum = st.summary(.day)
            check(sum.total.words == 12 && sum.total.apps["Notes"] == 12, "stats count words by app")
            check(sum.topMistakes.first?.0 == "teh → the", "stats keep common mistakes")
            check(sum.acceptRate == 0.5, "accept rate")
            check(st.summary(.month).perDay.count == 30 && st.summary(.week).perDay.last?.stats.words == 12, "week/month ranges end today")
            st.save()
            check(Stats(file: tmp).summary(.day).total.words == 12, "stats persist to disk")
        }
        try? FileManager.default.removeItem(at: tmp)
        let replyMsgs = ChatPrompt.messages(source: "Can you join Friday?", turns: [ChatModel.Turn(prompt: "Draft a reply", instruction: QuickAction.reply.instruction, isReply: true)])
        check(replyMsgs.first?.text.contains("message I received") == true, "reply helper prompt")

        // The card's sentence view: a fix is drawn into the sentence only when the sentence has its words there.
        let cardFix = Issue(range: NSRange(location: 0, length: 3), kind: .capitalization, original: "nah", replacement: "Nah", explanation: "")
        let ownSentence = Sentence(range: NSRange(location: 0, length: 24), text: "nah bro, that works fine")
        let staleSentence = Sentence(range: NSRange(location: 0, length: 26), text: "Vale un vistazo. Y despues")
        let shown = { (s: Sentence) in String(SuggestionText.make(cardFix, sentence: s, all: [cardFix]).characters) }
        check(shown(ownSentence).contains("Nah bro, that works fine"), "card shows a fix inside its own sentence")
        check(!shown(staleSentence).contains("despues"), "card never splices a fix into another text's sentence")

        print(failures == 0 ? "All passed" : "\(failures) failed")
        return failures == 0
    }

    /// `Emend --aitest`: runs one real check with the configured engine and prints what comes back.
    static func aiTest() async -> Bool {
        var sentences = [1: "I has a apple and it are red. after lunch we left but the store was closed", 2: "The meeting that we had was a meeting where things were discussed by us.", 3: "Thanks for your help."]
        if let custom = ProcessInfo.processInfo.environment["EMEND_CHECK_TEXT"] {
            sentences = Dictionary(uniqueKeysWithValues: TextTools.sentences(custom).enumerated().map { ($0.offset + 1, $0.element.text) })
        }
        print("Engine: \(AppSettings.shared.engine.rawValue)")
        do {
            let client = try AI.client()
            let opts = CheckPrompt.Options(languageName: "English (US)", tone: .professional, strictness: .standard, toneCheck: true)
            let start = Date()
            let raw = try await client.complete(system: CheckPrompt.system(opts), messages: [.init(role: .user, text: CheckPrompt.user(sentences.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }))],
                                                jsonSchema: CheckPrompt.schema, purpose: .check)
            print(String(format: "Reply in %.1fs", Date().timeIntervalSince(start)))
            guard let parsed = CheckPrompt.parse(raw, sentences: sentences) else { print("Unreadable reply:\n\(raw)"); return false }
            for (id, list) in parsed.sorted(by: { $0.key < $1.key }) {
                for i in list { print("  [\(id)] \(i.kind.rawValue): \"\(i.original)\" → \"\(i.replacement)\" (\(i.explanation))") }
            }
            return true
        } catch {
            print("Failed: \(error.localizedDescription)")
            return false
        }
    }

    /// `Emend --localtest MODEL_ID`: downloads a catalog model if needed, then runs a check and a rewrite with it.
    static func localTest(_ id: String) async -> Bool {
        let store = ModelStore.shared
        guard let m = store.model(id) else { print("Unknown model \(id)"); return false }
        if !store.installed.contains(id) {
            print("Downloading \(m.name) (\(m.sizeText))…")
            store.download(m)
            var last = -1
            while store.progress[id] != nil {
                let p = Int((store.progress[id] ?? 0) * 100)
                if p / 10 != last / 10 { print("  \(p)%"); last = p }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            if let e = store.errors[id] { print("Download failed: \(e)"); return false }
        }
        let client = LocalClient(model: m, path: store.path(m).path)
        var sentences = [1: "I has a apple and it are red. after lunch we left but the store was closed", 2: "The meeting that we had was a meeting where things were discussed by us.", 3: "Thanks for your help."]
        if let custom = ProcessInfo.processInfo.environment["EMEND_CHECK_TEXT"] {
            sentences = Dictionary(uniqueKeysWithValues: TextTools.sentences(custom).enumerated().map { ($0.offset + 1, $0.element.text) })
        }
        do {
            var t = Date()
            let opts = CheckPrompt.Options(languageName: "English (US)", tone: .professional, strictness: .standard, toneCheck: false)
            let raw = try await client.complete(system: CheckPrompt.system(opts),
                                                messages: [.init(role: .user, text: CheckPrompt.user(sentences.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }))],
                                                jsonSchema: CheckPrompt.schema, purpose: .check)
            print(String(format: "Check (incl. loading) %.1fs", Date().timeIntervalSince(t)))
            if ProcessInfo.processInfo.environment["EMEND_CHECK_TEXT"] != nil { print("Raw: \(raw)") }
            guard let parsed = CheckPrompt.parse(raw, sentences: sentences) else { print("Unreadable:\n\(raw)"); return false }
            for (sid, list) in parsed.sorted(by: { $0.key < $1.key }) {
                for i in list { print("  [\(sid)] \(i.kind.rawValue): \"\(i.original)\" → \"\(i.replacement)\"") }
            }
            t = Date()
            let chat = try await client.complete(system: ChatPrompt.system(tone: .professional, language: "English (US)", writeMode: false),
                                                 messages: ChatPrompt.messages(source: "hey can u send me the report by tmrw its urgent", turns: [.init(prompt: "make it professional")]),
                                                 jsonSchema: nil, purpose: .chat)
            print(String(format: "Rewrite %.1fs: %@", Date().timeIntervalSince(t), ChatPrompt.clean(chat)))
            print("— Plain continuation (local engine path)")
            for c in Self.completionCases {
                t = Date()
                let ctx = Autocomplete.Context(app: c.app, window: c.window, field: nil, after: c.after)
                let s = await Autocomplete.localSuggestion(before: c.before, context: ctx, length: .phrase, path: client.path)
                let shown = c.before.replacingOccurrences(of: "\n", with: "⏎").suffix(60)
                print(String(format: "Local %.2fs: …%@[%@]%@", Date().timeIntervalSince(t), String(shown), s, c.after))
            }
            print("— Instruction prompt (cloud / on-device path)")
            for c in Self.completionCases {
                t = Date()
                let ctx = Autocomplete.Context(app: c.app, window: c.window, field: nil, after: c.after)
                let words = await Autocomplete.wordCompletions(c.before)
                let user = Autocomplete.request(before: c.before, context: ctx, length: .phrase, tone: .natural, language: "English (US)", wordHint: words)
                let raw = try await client.complete(system: Autocomplete.system, messages: [.init(role: .user, text: user)],
                                                    jsonSchema: Autocomplete.schema, purpose: .complete)
                let picked = Autocomplete.pick(raw, after: c.before, length: .phrase)
                let shown = c.before.replacingOccurrences(of: "\n", with: "⏎").suffix(60)
                print(String(format: "Suggest %.1fs: …%@[%@]%@  (raw %@)", Date().timeIntervalSince(t), String(shown), picked, c.after, raw.replacingOccurrences(of: "\n", with: " ")))
            }
            return true
        } catch {
            print("Failed: \(error.localizedDescription)")
            return false
        }
    }

    /// Realistic autocomplete cases for --localtest: (app, window, text before, text after).
    struct CompletionCase { var app: String; var window: String; var before: String; var after = "" }
    static let completionCases: [CompletionCase] = [
        .init(app: "Mail", window: "Re: Project update", before: "Let me know if you have any"),
        .init(app: "Mail", window: "Re: Project update", before: "Thanks for the upd"),
        .init(app: "Slack", window: "design-team", before: "We still don't know how they did it. Let's ask"),
        .init(app: "Slack", window: "Priya Shah", before: "hey, are you free later today? i wanted to go over the"),
        .init(app: "Slack", window: "Priya Shah", before: "sounds good! i'll ping you when i'm"),
        .init(app: "Mail", window: "Re: Q3 budget", before: "Hi Priya,\n\nThanks for sending over the Q3 budget. I had a quick look and I think we can cut the marketing spend. Could we set up a call to discuss the"),
        .init(app: "Mail", window: "Offsite", before: "Hi team,\n\nJust a quick reminder that the offsite is next Thursday. Please make sure to"),
        .init(app: "Notion", window: "Postmortem", before: "The main reason we switched to Postgres was performance. Our queries were taking too"),
        .init(app: "Google Docs", window: "Paper draft", before: "In this paper, we propose a novel approach to"),
        .init(app: "Mail", window: "Automatic reply", before: "I'm out of the office until Monday with limited access to"),
        .init(app: "Messages", window: "Sam", before: "omg congrats on the new job!! when do you"),
        .init(app: "Mail", window: "Invoice", before: "Hi Tom,\n\nPlease find the attached invo"),
        .init(app: "Pages", window: "Brand notes", before: "We still need to finalise the colour palette and organi"),
        .init(app: "Slack", window: "Priya Shah", before: "Can you ", after: " the meeting to 3pm?"),
        .init(app: "Mail", window: "Re: Support request", before: "Thank you for your patience while we looked into this. Unfortunately, we"),
        .init(app: "Mail", window: "Re: Project update", before: "If you have any questions,"),
        .init(app: "Mail", window: "Re: Catching up", before: "Apologies for the delay in getting back to you, I've been"),
        .init(app: "Mail", window: "Re: Contract", before: "The contract renewal is due on"),
        .init(app: "Notes", window: "Groceries", before: "Groceries: eggs, milk, bread,"),
        .init(app: "Safari", window: "Inbox (3) - Gmail", before: "Hi Alex, I hope you're"),
    ]
}
