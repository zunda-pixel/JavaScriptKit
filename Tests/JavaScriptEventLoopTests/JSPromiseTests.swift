import XCTest

@testable import JavaScriptKit

final class JSPromiseTests: XCTestCase {
    func testPromiseThen() async throws {
        var p1 = JSPromise.resolve(JSValue.null)
        await withCheckedContinuation { continuation in
            p1 = p1.then { value in
                XCTAssertEqual(value, .null)
                continuation.resume()
                return JSValue.number(1.0).jsValue
            }
        }
        await withCheckedContinuation { continuation in
            p1 = p1.then { value in
                XCTAssertEqual(value, .number(1.0))
                continuation.resume()
                return JSPromise.resolve(JSValue.boolean(true)).jsValue
            }
        }
        await withCheckedContinuation { continuation in
            p1 = p1.then { value in
                XCTAssertEqual(value, .boolean(true))
                continuation.resume()
                return JSValue.undefined
            }
        }
        await withCheckedContinuation { continuation in
            p1 = p1.catch { error in
                XCTFail("Not fired due to no throw")
                return JSValue.undefined
            }
            .finally { continuation.resume() }
        }
    }

    func testPromiseCatch() async throws {
        var p2 = JSPromise.reject(JSValue.boolean(false))
        await withCheckedContinuation { continuation in
            p2 = p2.catch { error in
                XCTAssertEqual(error, .boolean(false))
                continuation.resume()
                return JSValue.boolean(true)
            }
        }
        await withCheckedContinuation { continuation in
            p2 = p2.then { value in
                XCTAssertEqual(value, .boolean(true))
                continuation.resume()
                return JSPromise.reject(JSValue.number(2.0)).jsValue
            }
        }
        await withCheckedContinuation { continuation in
            p2 = p2.catch { error in
                XCTAssertEqual(error, .number(2.0))
                continuation.resume()
                return JSValue.undefined
            }
        }
        await withCheckedContinuation { continuation in
            p2 = p2.finally { continuation.resume() }
        }
    }

    func testPromiseAndTimer() async throws {
        let start = JSDate().valueOf()
        let timeoutMilliseconds = 5.0
        var timer: JSTimer?

        var p3: JSPromise?
        await withCheckedContinuation { continuation in
            p3 = JSPromise { resolve in
                timer = JSTimer(millisecondsDelay: timeoutMilliseconds) {
                    continuation.resume()
                    resolve(.success(.undefined))
                }
            }
        }

        await withCheckedContinuation { continuation in
            p3?.then { _ in
                XCTAssertEqual(start + timeoutMilliseconds <= JSDate().valueOf(), true)
                continuation.resume()
                return JSValue.undefined
            }
        }

        // Ensure that users don't need to manage JSPromise lifetime
        await withCheckedContinuation { continuation in
            JSPromise.resolve(JSValue.boolean(true)).then { _ in
                continuation.resume()
                return JSValue.undefined
            }
        }
        withExtendedLifetime(timer) {}
    }

    private final class ReleaseCounter: @unchecked Sendable {
        var count = 0
    }

    private final class ReleaseTracker: Sendable {
        let counter: ReleaseCounter
        init(_ counter: ReleaseCounter) { self.counter = counter }
        deinit { counter.count += 1 }
    }

    /// Only one of the two closures is ever called, but both must be freed.
    func testThenReleasesBothClosures() async throws {
        func settle(_ promise: JSPromise, _ counter: ReleaseCounter) -> JSPromise {
            let onSuccess = ReleaseTracker(counter)
            let onFailure = ReleaseTracker(counter)
            return promise.then(
                success: { _ -> JSValue in withExtendedLifetime(onSuccess) { .string("success") } },
                failure: { _ -> JSValue in withExtendedLifetime(onFailure) { .string("failure") } }
            )
        }

        let resolved = ReleaseCounter()
        let resolvedValue = try await settle(JSPromise.resolve(1), resolved).value
        XCTAssertEqual(resolvedValue, .string("success"))
        XCTAssertEqual(resolved.count, 2)

        let rejected = ReleaseCounter()
        let rejectedValue = try await settle(JSPromise.reject(1), rejected).value
        XCTAssertEqual(rejectedValue, .string("failure"))
        XCTAssertEqual(rejected.count, 2)
    }

    func testAsyncThenReleasesBothClosures() async throws {
        func settle(_ promise: JSPromise, _ counter: ReleaseCounter) -> JSPromise {
            let onSuccess = ReleaseTracker(counter)
            let onFailure = ReleaseTracker(counter)
            return promise.then(
                success: { _ async throws(JSException) -> JSValue in
                    await Task.yield()
                    return withExtendedLifetime(onSuccess) { .string("success") }
                },
                failure: { _ async throws(JSException) -> JSValue in
                    await Task.yield()
                    return withExtendedLifetime(onFailure) { .string("failure") }
                }
            )
        }

        let resolved = ReleaseCounter()
        let resolvedValue = try await settle(JSPromise.resolve(1), resolved).value
        XCTAssertEqual(resolvedValue, .string("success"))
        XCTAssertEqual(resolved.count, 2)

        let rejected = ReleaseCounter()
        let rejectedValue = try await settle(JSPromise.reject(1), rejected).value
        XCTAssertEqual(rejectedValue, .string("failure"))
        XCTAssertEqual(rejected.count, 2)
    }

    /// The closure of `then` is not called for a rejected promise, nor that of `catch` for a resolved one.
    func testSingleHandlerIsReleasedWithoutBeingCalled() async throws {
        let counter = ReleaseCounter()
        func then(_ promise: JSPromise) -> JSPromise {
            let tracker = ReleaseTracker(counter)
            return promise.then { _ -> JSValue in withExtendedLifetime(tracker) { .string("then") } }
        }
        func asyncThen(_ promise: JSPromise) -> JSPromise {
            let tracker = ReleaseTracker(counter)
            return promise.then { _ async throws(JSException) -> JSValue in
                await Task.yield()
                return withExtendedLifetime(tracker) { .string("then") }
            }
        }
        func `catch`(_ promise: JSPromise) -> JSPromise {
            let tracker = ReleaseTracker(counter)
            return promise.catch { _ -> JSValue in withExtendedLifetime(tracker) { .string("catch") } }
        }
        func asyncCatch(_ promise: JSPromise) -> JSPromise {
            let tracker = ReleaseTracker(counter)
            return promise.catch { _ async throws(JSException) -> JSValue in
                await Task.yield()
                return withExtendedLifetime(tracker) { .string("catch") }
            }
        }

        for attach in [then, asyncThen] {
            counter.count = 0
            do {
                _ = try await attach(JSPromise.reject("reason")).value
                XCTFail("The promise must stay rejected")
            } catch {
                XCTAssertEqual((error as? JSException)?.thrownValue, .string("reason"))
            }
            XCTAssertEqual(counter.count, 1)

            let value = try await attach(JSPromise.resolve(1)).value
            XCTAssertEqual(value, .string("then"))
            XCTAssertEqual(counter.count, 2)
        }
        for attach in [`catch`, asyncCatch] {
            counter.count = 0
            let value = try await attach(JSPromise.resolve("value")).value
            XCTAssertEqual(value, .string("value"))
            XCTAssertEqual(counter.count, 1)

            let caught = try await attach(JSPromise.reject(1)).value
            XCTAssertEqual(caught, .string("catch"))
            XCTAssertEqual(counter.count, 2)
        }
    }

    /// The closure that is not called ends while the table of closures changes.
    func testThenReleasesAClosureWhoseCaptureUsesClosures() async throws {
        final class ClosureUser: Sendable {
            deinit { JSOneshotClosure { _ in .undefined }.release() }
        }
        func settle(_ promise: JSPromise) -> JSPromise {
            let user = ClosureUser()
            return promise.then(
                success: { _ -> JSValue in .string("success") },
                failure: { _ -> JSValue in withExtendedLifetime(user) { .string("failure") } }
            )
        }
        let value = try await settle(JSPromise.resolve(1)).value
        XCTAssertEqual(value, .string("success"))
    }
}
