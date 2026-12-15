import Foundation

private actor ConcurrencyProbe {
    private var running = 0
    private(set) var maximum = 0

    func read(_ i: Int) async -> Int {
        running += 1
        maximum = max(maximum, running)
        defer { running -= 1 }
        try? await Task.sleep(for: .milliseconds((6 - i % 6) * 2))
        return i * 2
    }
}

@main
struct RefactorChecks {
    struct Row: Identifiable {
        let id: Int
    }

    @MainActor static func main() async throws {
        try identity()
        statuses()
        shelf()
        downloads()
        try await pagination()
        await progressiveLoading()
        let probe = ConcurrencyProbe()
        let values = Array(1...24)
        let result = await orderedMap(values) { await probe.read($0) }
        let peak = await probe.maximum
        precondition((1...6).contains(peak) && result == values.map { $0 * 2 })
        print("Projecteur et Platine — profils, statuts, liens TV, téléchargements et pagination vérifiés")
        print("24 lectures ordonnées, \(peak) simultanées au maximum")
    }

    @MainActor static func progressiveLoading() async {
        // Le second rayon doit apparaître même si le premier n’a pas répondu.
        let (gate, release) = AsyncStream<Void>.makeStream()
        var updates: [Int] = []
        await mapAsCompleted([0, 1], limit: 2) { number in
            if number == 0 { for await _ in gate { break } }
            return number
        } apply: { index, number in
            MainActor.preconditionIsolated()
            precondition(index == number)
            updates.append(index)
            if index == 1 { release.finish() }
        }
        precondition(updates == [1, 0])
        let partial = await orderedMap([1, 2, 3]) { $0 == 2 ? nil : $0 }
        precondition(partial == [1, nil, 3])
        let cancelled = Task { @MainActor in
            var applied = 0
            await mapAsCompleted(Array(0..<10), limit: 1) { $0 } apply: { _, _ in
                MainActor.preconditionIsolated()
                applied += 1
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return applied
        }
        let count = await cancelled.value
        precondition(count == 1)
    }

    static func identity() throws {
        let original = Account(server: "local", userId: "1", userName: "Anne")
        let updated = Account(server: "local", userId: "1", userName: "Annie")
        let other = Account(server: "other", userId: "1", userName: "Anne")
        let values = [original, other, updated]
        precondition(Set(values).count == 2)
        let decoded = try JSONDecoder().decode([Account].self, from: JSONEncoder().encode(values))
        let restored = Account.deduplicated(decoded)
        precondition(restored.map(\.userName) == ["Annie", "Anne"])
        precondition(restored.map(\.id) == [original.id, other.id])
    }

    static func statuses() {
        for raw in ["pending", "searching", "importing", "retrying"] {
            let status = DownloadStatus(raw)
            precondition(status.category == .active && status.action == .none)
        }
        for raw in ["completed", "imported", "partial"] {
            let status = DownloadStatus(raw)
            precondition(status.category == .done && status.action == .none)
        }
        for raw in ["queued", "downloading", "processing"] {
            precondition(DownloadStatus(raw).action == .manage)
        }
        for raw in ["failed", "cancelled"] {
            precondition(DownloadStatus(raw).action == .retry)
        }
        for raw in ["", "future"] {
            let status = DownloadStatus(raw)
            precondition(status.category == .unknown && status.action == .none && !status.title.isEmpty)
        }
    }

    static func shelf() {
        for action in [ShelfDestination.Action.play, .item] {
            let link = ShelfDestination(action, id: "été?#")!
            precondition(ShelfDestination(url: link.url) == link)
        }
        for raw in ["other://item/123", "projecteur://item/", "projecteur://other/1",
                    "projecteur://play/1/2", "projecteur://play/a%2Fb"] {
            precondition(ShelfDestination(url: URL(string: raw)!) == nil)
        }
        let account = ShelfAccount(server: "local", userId: "u", account: "k")
        precondition(ShelfAccount(account.dictionary)?.account == "k")
        precondition(ShelfAccount(["account": "k"]) == nil)
    }

    static func downloads() {
        let old = DownloadAttempt(itemID: "A", token: nil, taskID: nil)
        let next = DownloadAttempt(itemID: "A", token: "one", taskID: 1)
        precondition(old.matches(description: "A", taskID: 2))
        precondition(next.matches(description: "one", taskID: 1))
        precondition(!next.matches(description: "one", taskID: 2))
        precondition(!next.matches(description: "two", taskID: 1))
        precondition(!next.matches(description: "A", taskID: 1))
        for path in ["Library/video", "/new/Library/video", "/old/Library/video"] {
            precondition(DownloadLocation.relative(path, home: "/new") == "Library/video")
        }
        precondition(DownloadLocation.relative("Library/../video") == nil)
    }

    @MainActor static func pagination() async throws {
        let loader = CursorLoader<Row>()
        var calls: [String?] = []
        do {
            _ = try await loader.load { cursor in
                calls.append(cursor)
                if cursor == nil { return ([Row(id: 1), Row(id: 1)], "next") }
                throw URLError(.timedOut)
            }
            preconditionFailure("La panne doit être remontée")
        } catch URLError.timedOut {}
        let rows = try await loader.load { cursor in
            calls.append(cursor)
            return ([Row(id: 1), Row(id: 2)], nil)
        }
        precondition(calls == [nil, "next", "next"] && rows.map(\.id) == [1, 2])

        do {
            _ = try await loader.load { _ in ([], "cycle") }
            preconditionFailure("Un curseur répété doit arrêter le parcours")
        } catch CursorLoader<Row>.Failure.cycle {}
        let empty = try await loader.load(query: "autre") { cursor in
            precondition(cursor == nil)
            return ([], nil)
        }
        precondition(empty.isEmpty)

        do {
            _ = try await loader.load { _ in
                _ = try await loader.load(query: "nouveau") { _ in ([Row(id: 3)], nil) }
                return ([Row(id: 4)], nil)
            }
            preconditionFailure("Le premier parcours ne peut pas écraser le deuxième")
        } catch is CancellationError {}
    }
}
