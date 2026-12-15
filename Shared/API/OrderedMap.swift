import Foundation

/// Un budget partagé par toutes les lectures d’une page. L’interface peut recevoir
/// chaque résultat immédiatement. Le tableau final reste dans l’ordre d’entrée.
nonisolated func orderedMap<Input: Sendable, Output: Sendable>(
    _ input: [Input], limit: Int = 6,
    onResult: (@MainActor @Sendable (Int, Output) -> Void)? = nil,
    transform: @escaping @Sendable (Input) async -> Output
) async -> [Output] {
    await withTaskGroup(of: (Int, Output).self) { group in
        var next = 0
        var values = [Output?](repeating: nil, count: input.count)
        while next < input.count && next < max(1, limit) && !Task.isCancelled {
            let index = next
            group.addTask { (index, await transform(input[index])) }
            next += 1
        }
        while let (index, result) = await group.next() {
            if Task.isCancelled { group.cancelAll(); return [] }
            values[index] = .some(result)
            if let onResult { await onResult(index, result) }
            if Task.isCancelled { group.cancelAll(); return [] }
            if next < input.count {
                let position = next
                group.addTask { (position, await transform(input[position])) }
                next += 1
            }
        }
        return values.compactMap { $0 }
    }
}

/// Publier sur l’acteur principal, y compris si le groupe tourne sur un autre exécuteur.
@MainActor func mapAsCompleted<Input: Sendable, Output: Sendable>(
    _ input: [Input], limit: Int = 6,
    transform: @escaping @Sendable (Input) async -> Output,
    apply: @escaping @MainActor @Sendable (Int, Output) -> Void
) async {
    _ = await orderedMap(input, limit: limit, onResult: apply, transform: transform)
}
