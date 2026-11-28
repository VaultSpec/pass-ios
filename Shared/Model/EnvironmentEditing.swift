import Foundation
import PassCore

/// A variable while it's being edited: a stable identity even while its key is typed.
struct EditableVariable: Identifiable, Equatable {
    let id = UUID()
    var variable: EnvVariable

    static func list(_ variables: [EnvVariable]) -> [EditableVariable] { variables.map { EditableVariable(variable: $0) } }
}

enum EnvironmentCheck {
    /// What's wrong with the keys, if anything: invalid names or the same name twice.
    static func problem(_ list: [EditableVariable]) -> String? {
        let keys = list.map(\.variable.key).filter { !$0.isEmpty }
        if let bad = keys.first(where: { !EnvVariable.isValidKey($0) }) {
            return "“\(bad)” isn't a valid name: letters, digits, _ . - and not starting with a digit."
        }
        var seen = Set<String>()
        if let duplicate = keys.first(where: { !seen.insert($0).inserted }) { return "\(duplicate) is there twice." }
        return nil
    }

    /// The variables to save: rows without a name are dropped.
    static func cleaned(_ list: [EditableVariable]) -> [EnvVariable] {
        list.map(\.variable).filter { !$0.key.isEmpty }
    }
}
