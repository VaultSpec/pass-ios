import Foundation
import Testing
@testable import PassCore

struct UsernamePinGeneratorTests {
    @Test func weakPins() {
        for pin in ["0000", "1111", "1234", "4321", "9012", "8765", "1212", "4545", "2580", "1999", "2024", "123456", "654321",
                    "112233", "123123", "000000", "121212", "11112222", "abcd", ""] {
            #expect(PinGenerator.isWeak(pin), "\(pin) should be weak")
        }
        for pin in ["3816", "7294", "5071", "830462", "4719", "295841", "60183927"] {
            #expect(!PinGenerator.isWeak(pin), "\(pin) should be fine")
        }
    }

    @Test func pinsHaveTheLengthAndAreNeverWeak() {
        for length in [4, 6, 9, 16] {
            for _ in 0..<200 {
                let pin = PinGenerator.generate(length: length)
                #expect(pin.count == length)
                #expect(pin.allSatisfy(\.isASCII) && pin.allSatisfy(\.isNumber))
                #expect(!PinGenerator.isWeak(pin))
            }
        }
        #expect(PinGenerator.generate(length: 1).count == 3)
        #expect(PinGenerator.generate(length: 40).count == 16)
    }

    @Test func usernameShapes() throws {
        let adjectives = UsernameGenerator.adjectives.joined(separator: "|")
        let nouns = UsernameGenerator.nouns.joined(separator: "|")
        func check(_ g: UsernameGenerator, _ pattern: String) throws {
            let regex = try Regex(pattern).ignoresCase(false)
            for _ in 0..<200 {
                let name = g.generate()
                #expect(name.wholeMatch(of: regex) != nil, "\(name) doesn't match \(pattern)")
            }
        }
        let cap = { (list: String) in "(?:\(list.split(separator: "|").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "|")))" }
        try check(UsernameGenerator(), "\(cap(adjectives))\(cap(nouns))[1-9][0-9]{2}")
        try check(UsernameGenerator(words: 3, separator: .underscore, capitalize: false, digits: false),
                  "(?:\(adjectives))_(?:\(adjectives))_(?:\(nouns))")
        try check(UsernameGenerator(words: 2, separator: .dot, capitalize: false, digits: true), "(?:\(adjectives))\\.(?:\(nouns))\\.[1-9][0-9]{2}")
        try check(UsernameGenerator(words: 3, separator: .dash, capitalize: true, digits: true),
                  "\(cap(adjectives))-\(cap(adjectives))-\(cap(nouns))[1-9][0-9]")
    }

    @Test func usernameWordsDontRepeat() {
        let g = UsernameGenerator(words: 3, separator: .dash, capitalize: false, digits: false)
        for _ in 0..<300 {
            let parts = g.generate().split(separator: "-")
            #expect(Set(parts).count == parts.count)
        }
    }
}
