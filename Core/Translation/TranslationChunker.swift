import Foundation

/// Пробелы и переносы принадлежат исходнику, а не модели. Ни один grapheme не режется по байтам.
enum TranslationPiece: Equatable, Sendable {
    case text(String)
    case literal(String)
    var original: String { switch self { case .text(let value), .literal(let value): value } }
}

enum TranslationChunker {
    /// 1700 UTF-8 bytes — консервативная верхняя граница token count для byte-fallback BPE.
    /// Оставляет место в контексте 4096 для инструкции, template и до 1536 output tokens.
    nonisolated static func pieces(_ text: String, maximumBytes: Int = 1700) -> [TranslationPiece] {
        precondition(maximumBytes >= 4)
        let characters = Array(text)
        var result: [TranslationPiece] = []
        var start = 0
        while start < characters.count {
            if characters[start].isWhitespace {
                var end = start + 1
                while end < characters.count && characters[end].isWhitespace { end += 1 }
                result.append(.literal(String(characters[start..<end])))
                start = end
                continue
            }
            var end = start
            var bytes = 0
            var wordBoundary: Int?
            var sentenceBoundary: Int?
            while end < characters.count {
                let character = characters[end]
                // Переносы сохраняются буквально: модель никогда не склеивает абзацы.
                if character.isNewline { break }
                let cost = String(character).utf8.count
                if bytes + cost > maximumBytes { break }
                bytes += cost
                if character.isWhitespace { wordBoundary = end }
                end += 1
                if ".!?。！？".contains(character) { sentenceBoundary = end }
            }
            // Чрезвычайно длинный grapheme (combining marks) не помещается: не теряем символы,
            // возвращаем его целиком, engine выдаст понятную ошибку до запроса.
            if end == start { end += 1 }
            if end < characters.count, !characters[end].isNewline {
                if let boundary = sentenceBoundary, boundary > start + (end - start) / 2 { end = boundary }
                else if let boundary = wordBoundary, boundary > start { end = boundary }
            }
            while end > start && characters[end - 1].isWhitespace { end -= 1 }
            if end == start { end += 1 }
            result.append(.text(String(characters[start..<end])))
            start = end
        }
        return result
    }

    /// Разбивает фрагменты по двум лимитам, сохраняя пробелы на их исходных позициях.
    nonisolated static func batches(_ pieces: [TranslationPiece], maximumBytes: Int,
                                    maximumItems: Int) -> [([TranslationPiece], [String])] {
        var batches: [([TranslationPiece], [String])] = []
        var index = 0
        while index < pieces.count {
            var group: [TranslationPiece] = []
            var texts: [String] = []
            var bytes = 0
            groupLoop: while index < pieces.count {
                let piece = pieces[index]
                if case .text(let input) = piece {
                    let cost = input.utf8.count
                    if !texts.isEmpty && (texts.count >= maximumItems || bytes + cost > maximumBytes) {
                        break groupLoop
                    }
                    texts.append(input)
                    bytes += cost
                }
                group.append(piece)
                index += 1
            }
            batches.append((group, texts))
        }
        return batches
    }

    /// Проверяются URL и шаблонные placeholders, которые нельзя переводить или терять.
    nonisolated static func protectedFragments(in text: String) -> [String] {
        // Полноширинные скобки и знаки препинания CJK не входят в адрес: после него они идут без пробела.
        let pattern = #"https?://[^\s<>\"\)（）。，、！？；：「」『』《》【】]+|\{[A-Za-z_][A-Za-z0-9_.-]*\}|%\d*\$?[@dsf]"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        // Знак в конце предложения принадлежит тексту, а не адресу: переводчик вправе заменить его.
        let trailing = CharacterSet(charactersIn: ".,;:!?'…—–»”’]")
        return expression.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap { match in
            guard let range = Range(match.range,in:text) else { return nil }
            var fragment = String(text[range])
            if fragment.hasPrefix("http") {
                while let last = fragment.unicodeScalars.last, trailing.contains(last) { fragment.unicodeScalars.removeLast() }
            }
            return fragment
        }
    }
    nonisolated static func preservesProtectedFragments(source: String, output: String) -> Bool {
        let fragments = protectedFragments(in:source)
        return Set(fragments).allSatisfy { fragment in
            source.components(separatedBy:fragment).count == output.components(separatedBy:fragment).count
        }
    }
}
