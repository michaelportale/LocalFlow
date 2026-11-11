import AVFoundation
import Speech

private enum FixtureError: Error { case failed }

@main
enum PreparationChecks {
    @MainActor static func main() async {
        do {
            try await run()
            print("PASS: speech preparation ownership, cancellation and vocabulary checks; no microphone or UI")
        } catch {
            fputs("FAIL: preparation checks: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func check(_ passed: @autoclosure () -> Bool, _ message: String) {
        guard passed() else { fputs("FAIL: \(message)\n", stderr); exit(1) }
        print("PASS: \(message)")
    }

    @MainActor private static func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !condition() {
            guard ContinuousClock.now < deadline else { throw FixtureError.failed }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    // Real Speech objects, deliberately unprepared: tests control only scheduling and vocabulary.
    @MainActor private static func fixture(_ vocabulary: [String]) -> PreparedSpeech {
        let transcriber = DictationTranscriber(locale: Locale(identifier: "en-US"), contentHints: [], transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
        return PreparedSpeech(transcriber: transcriber, analyzer: SpeechAnalyzer(modules: [transcriber]),
                              format: AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!, vocabulary: vocabulary)
    }

    @MainActor private static func run() async throws {
        var vocabulary = ["first term"]
        var vocabularyFails = false
        var made: [PreparedSpeech] = []
        var disposed: [ObjectIdentifier] = []
        let cache = SpeechPreparation(loadVocabulary: {
            if vocabularyFails { throw FixtureError.failed }
            return vocabulary
        }, factory: { terms in
            let prepared = fixture(terms)
            made.append(prepared)
            return prepared
        }, dispose: { prepared in
            disposed.append(ObjectIdentifier(prepared.analyzer))
            await prepared.analyzer.cancelAndFinishNow()
        })
        cache.warm()
        cache.warm()
        try await eventually { made.count == 1 }
        let first = try await cache.take()
        check(first.analyzer === made[0].analyzer && made.count == 1, "take reuses the one prewarmed analyzer")
        check(disposed.isEmpty, "a taken analyzer belongs to the caller")
        await first.analyzer.cancelAndFinishNow()
        let next = try await cache.take()
        check(next.analyzer !== first.analyzer && made.count == 2, "each take receives a fresh single-use analyzer")
        await next.analyzer.cancelAndFinishNow()

        cache.warm()
        try await eventually { made.count == 3 }
        vocabulary = ["changed term"]
        let changed = try await cache.take()
        check(changed.vocabulary == ["changed term"] && made.count == 4, "changed vocabulary rebuilds unused preparation")
        check(disposed == [ObjectIdentifier(made[2].analyzer)], "stale-vocabulary analyzer is disposed once")
        await changed.analyzer.cancelAndFinishNow()

        cache.warm()
        try await eventually { made.count == 5 }
        cache.discard()
        try await eventually { disposed.count == 2 }
        check(disposed.last == ObjectIdentifier(made[4].analyzer), "discard disposes a completed unused preparation")

        cache.warm()
        try await eventually { made.count == 6 }
        vocabularyFails = true
        do {
            let unexpected = try await cache.take()
            await unexpected.analyzer.cancelAndFinishNow()
            check(false, "failed vocabulary reload must prevent handing out preparation")
        } catch FixtureError.failed {}
        check(disposed.count == 3 && disposed.last == ObjectIdentifier(made[5].analyzer),
              "vocabulary reload failure disposes the claimed preparation")
        vocabularyFails = false

        var continuation: CheckedContinuation<Void, Never>?
        var slowMade: [PreparedSpeech] = []
        var slowDisposed: [ObjectIdentifier] = []
        let slow = SpeechPreparation(loadVocabulary: { ["test"] }, factory: { terms in
            let prepared = fixture(terms)
            slowMade.append(prepared)
            if slowMade.count == 1 { await withCheckedContinuation { continuation = $0 } }
            return prepared
        }, dispose: { prepared in
            slowDisposed.append(ObjectIdentifier(prepared.analyzer))
            await prepared.analyzer.cancelAndFinishNow()
        })
        slow.warm()
        slow.warm()
        try await eventually { continuation != nil }
        check(slowMade.count == 1, "concurrent warm calls share the same in-flight work")
        slow.discard()
        slow.warm()
        try await eventually { slowMade.count == 2 }
        continuation?.resume()
        try await eventually { slowDisposed.count == 1 }
        let fresh = try await slow.take()
        check(slowMade.count == 2 && slowDisposed == [ObjectIdentifier(slowMade[0].analyzer)] && fresh.analyzer === slowMade[1].analyzer,
              "discard invalidates and disposes a late result without poisoning the next generation")
        await fresh.analyzer.cancelAndFinishNow()

        var waiting: CheckedContinuation<Void, Never>?
        var canceledDisposed = 0
        let cancellable = SpeechPreparation(loadVocabulary: { [] }, factory: { terms in
            let prepared = fixture(terms)
            await withCheckedContinuation { waiting = $0 }
            return prepared
        }, dispose: { prepared in
            canceledDisposed += 1
            await prepared.analyzer.cancelAndFinishNow()
        })
        cancellable.warm()
        try await eventually { waiting != nil }
        var waiterStarted = false
        let waiter = Task {
            waiterStarted = true
            return try await cancellable.take()
        }
        try await eventually { waiterStarted }
        waiter.cancel()
        waiting?.resume()
        do {
            let unexpected = try await waiter.value
            await unexpected.analyzer.cancelAndFinishNow()
            check(false, "canceled take must not return an analyzer")
        } catch is CancellationError {}
        check(canceledDisposed == 1, "canceled take disposes an eventual result exactly once")

        var claimedGate: CheckedContinuation<Void, Never>?
        var claimedStarted = false
        let claimedCache = SpeechPreparation(loadVocabulary: { [] }, factory: { terms in
            let prepared = fixture(terms)
            await withCheckedContinuation { claimedGate = $0 }
            return prepared
        })
        claimedCache.warm()
        try await eventually { claimedGate != nil }
        let claimedWaiter = Task {
            claimedStarted = true
            return try await claimedCache.take()
        }
        try await eventually { claimedStarted }
        claimedCache.discard()
        claimedGate?.resume()
        let claimed = try await claimedWaiter.value
        check(claimed.vocabulary.isEmpty, "cache discard cannot cancel a preparation already claimed by take")
        await claimed.analyzer.cancelAndFinishNow()

        var attempts = 0
        let retry = SpeechPreparation(loadVocabulary: { [] }, factory: { terms in
            attempts += 1
            if attempts == 1 { throw FixtureError.failed }
            return fixture(terms)
        })
        retry.warm()
        try await eventually { attempts == 1 }
        let retried = try await retry.take()
        check(attempts == 2, "a recovered speculative warm failure does not reject the next recording")
        await retried.analyzer.cancelAndFinishNow()

        var failedAttempts = 0
        let failing = SpeechPreparation(loadVocabulary: { [] }, factory: { _ in
            failedAttempts += 1
            throw FixtureError.failed
        })
        failing.warm()
        try await eventually { failedAttempts == 1 }
        do {
            let unexpected = try await failing.take()
            await unexpected.analyzer.cancelAndFinishNow()
            check(false, "the current preparation attempt must propagate its failure")
        } catch FixtureError.failed {}
        check(failedAttempts == 2, "take tries once after failed warm and reports the current failure without a retry loop")
    }
}
