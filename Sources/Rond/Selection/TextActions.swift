import AppKit
import NaturalLanguage

struct BarAction: Identifiable {
    enum Label {
        case symbol(String)
        case text(String)
    }

    let id = UUID()
    let label: Label
    let help: String
    let perform: () -> Void
}

/// Choisit les actions de la barre selon le texte sélectionné.
@MainActor
enum TextActions {
    static func build(for context: SelectionContext, dismiss: @escaping () -> Void) -> [BarAction] {
        let text = context.text
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var actions: [BarAction] = []
        func add(_ label: BarAction.Label, _ help: String, _ run: @escaping () -> Void) {
            actions.append(BarAction(label: label, help: help, perform: { run(); dismiss() }))
        }

        add(.symbol("doc.on.doc"), "Copier") { ActionRunner.copy(text) }

        if let link = detectLink(trimmed) {
            if link.scheme == "mailto" {
                add(.symbol("envelope"), "Écrire un e-mail") { NSWorkspace.shared.open(link) }
            } else {
                add(.symbol("safari"), "Ouvrir le lien") { NSWorkspace.shared.open(link) }
            }
        }

        let calculation = Calculator.evaluate(trimmed)
        if let result = calculation {
            add(.text("= \(result)"), "Copier le résultat") { ActionRunner.copy(result) }
        }

        add(.symbol("magnifyingglass"), "Rechercher sur le web") {
            open("https://www.google.com/search?q=\(encode(trimmed))")
        }

        add(.symbol("character.bubble"), "Traduire") {
            let target = NLLanguageRecognizer.dominantLanguage(for: trimmed) == .french ? "en" : "fr"
            open("https://translate.google.com/?sl=auto&tl=\(target)&text=\(encode(trimmed))&op=translate")
        }

        if isSingleWord(trimmed), let url = URL(string: "dict://\(encode(trimmed))") {
            add(.symbol("character.book.closed"), "Définition") { NSWorkspace.shared.open(url) }
        }

        add(.symbol("sparkle"), "Demander à Claude") {
            open("https://claude.ai/new?q=\(encode(trimmed))")
        }

        if context.editable, trimmed.rangeOfCharacter(from: .letters) != nil {
            add(.text("Aa"), "Majuscules / minuscules") {
                SelectionReader.replaceSelection(with: toggledCase(text), element: context.element)
            }
        }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
        if words > 1, calculation == nil {
            add(.text("\(words) mots"), "\(trimmed.count) caractères — copier le décompte") {
                ActionRunner.copy("\(words) mots, \(trimmed.count) caractères")
            }
        }
        return actions
    }

    static func toggledCase(_ text: String) -> String {
        if text == text.uppercased() { return text.lowercased() }
        if text == text.lowercased() { return text.capitalized(with: Locale(identifier: "fr_FR")) }
        return text.uppercased()
    }

    private static func detectLink(_ text: String) -> URL? {
        guard !text.isEmpty, text.count < 2000, !text.contains(where: { $0.isWhitespace }) else { return nil }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
              let match = detector.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.range.length == (text as NSString).length else { return nil }
        return match.url
    }

    private static func isSingleWord(_ text: String) -> Bool {
        !text.isEmpty && text.count <= 40 && text.allSatisfy { $0.isLetter || $0 == "-" || $0 == "'" || $0 == "’" }
    }

    private static func encode(_ text: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?#/")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    private static func open(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }
}

/// Petite calculatrice : « 12 × 4,5 + 3 » → « 57 ».
enum Calculator {
    static func evaluate(_ raw: String) -> String? {
        guard raw.count <= 120 else { return nil }
        var source = raw
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: ",", with: ".")
        if source.hasSuffix("=") { source.removeLast() }
        let allowed = CharacterSet(charactersIn: "0123456789.+-*/^() xX")
        guard !source.isEmpty, source.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        source = source.replacingOccurrences(of: "x", with: "*").replacingOccurrences(of: "X", with: "*")
        // Il faut un vrai calcul (pas un numéro de téléphone ni une date).
        let looksLikeMath = source.range(of: #"\d\s*[+*/^]\s*[\d(]|\d\s+-\s+\d|\)\s*[-+*/^]|^\s*\("#,
                                         options: .regularExpression) != nil
        let looksLikeDate = source.range(of: #"^\s*\d{1,2}\s*/\s*\d{1,2}\s*/\s*\d{2,4}\s*$"#,
                                         options: .regularExpression) != nil
        guard looksLikeMath, !looksLikeDate else { return nil }
        var parser = Parser(characters: Array(source.filter { !$0.isWhitespace }))
        guard let value = parser.expression(), parser.isAtEnd, value.isFinite else { return nil }
        return format(value)
    }

    private static func format(_ value: Double) -> String {
        if abs(value) < 1e15, value == value.rounded() { return String(Int64(value)) }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 8
        formatter.usesGroupingSeparator = false
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private struct Parser {
        let characters: [Character]
        var index = 0
        var isAtEnd: Bool { index >= characters.count }
        private var current: Character? { isAtEnd ? nil : characters[index] }

        init(characters: [Character]) { self.characters = characters }

        mutating func expression() -> Double? {
            guard var value = term() else { return nil }
            while let op = current, op == "+" || op == "-" {
                index += 1
                guard let rhs = term() else { return nil }
                value = op == "+" ? value + rhs : value - rhs
            }
            return value
        }

        mutating func term() -> Double? {
            guard var value = power() else { return nil }
            while let op = current, op == "*" || op == "/" {
                index += 1
                guard let rhs = power() else { return nil }
                if op == "/" {
                    guard rhs != 0 else { return nil }
                    value /= rhs
                } else {
                    value *= rhs
                }
            }
            return value
        }

        mutating func power() -> Double? {
            guard let base = unary() else { return nil }
            if current == "^" {
                index += 1
                guard let exponent = power() else { return nil }
                return pow(base, exponent)
            }
            return base
        }

        mutating func unary() -> Double? {
            if current == "-" { index += 1; return unary().map { -$0 } }
            if current == "+" { index += 1; return unary() }
            return primary()
        }

        mutating func primary() -> Double? {
            if current == "(" {
                index += 1
                let value = expression()
                guard current == ")" else { return nil }
                index += 1
                return value
            }
            var digits = ""
            while let c = current, c.isNumber || c == "." {
                digits.append(c)
                index += 1
            }
            return Double(digits)
        }
    }
}
