/// Waits for values from a stream, with a deadline.
struct FirstValue<Element: Sendable>: Sendable {
    let stream: AsyncStream<Element>

    /// The next value that fits. Throws when the stream ends or the time runs out.
    func next(where fits: @escaping @Sendable (Element) -> Bool = { _ in true }) async throws -> Element {
        try await Deadline().run { [stream] in
            for await value in stream where fits(value) { return value }
            throw CancellationError()
        }
    }
}
