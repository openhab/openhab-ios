// Copyright (c) 2010-2026 Contributors to the openHAB project
//
// See the NOTICE file(s) distributed with this work for additional
// information.
//
// This program and the accompanying materials are made available under the
// terms of the Eclipse Public License 2.0 which is available at
// http://www.eclipse.org/legal/epl-2.0
//
// SPDX-License-Identifier: EPL-2.0

import Foundation
import OpenHABCore
import Testing

/// Stand-in for the dispatcher's `Task.sleep`.
///
/// `wait` parks until `step()` resumes the oldest call, so a throttle test can
/// end the interval itself. Cancelling a waiting task resumes its own call.
@MainActor
private final class ManualSleep {
    private final class Wait: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var isFinished = false

        func store(_ continuation: CheckedContinuation<Void, Never>) {
            lock.lock()
            if isFinished {
                lock.unlock()
                continuation.resume()
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }

        func finish() {
            lock.lock()
            isFinished = true
            let continuation = continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume()
        }
    }

    private var waits: [Wait] = []

    func wait(_: Duration) async {
        let wait = Wait()
        waits.append(wait)
        await withTaskCancellationHandler {
            await withCheckedContinuation { wait.store($0) }
        } onCancel: {
            wait.finish()
        }
    }

    func step() async {
        while waits.isEmpty {
            await Task.yield()
        }
        waits.removeFirst().finish()
        await Task.yield()
    }
}

@MainActor
struct WidgetCommandDispatcherTests {
    @Test("Empty string command is dispatched for item name")
    func emptyStringCommandIsDispatchedForItemName() {
        let dispatcher = WidgetCommandDispatcher()
        var received: (itemname: String, command: String)?

        dispatcher.send("", for: "MyItem", policy: .immediate) { itemname, command in
            received = (itemname, command)
        }

        #expect(received?.itemname == "MyItem")
        #expect(received?.command.isEmpty == true)
    }

    @Test("Nil command is still ignored for item name")
    func nilCommandIsIgnoredForItemName() {
        let dispatcher = WidgetCommandDispatcher()
        var callCount = 0

        dispatcher.send(nil, for: "MyItem", policy: .immediate) { _, _ in
            callCount += 1
        }

        #expect(callCount == 0)
    }

    @Test("Throttle sends the first value immediately and the latest value on the interval")
    func throttleSendsWhileValuesKeepArriving() async {
        let interval = ManualSleep()
        let dispatcher = WidgetCommandDispatcher(sleep: interval.wait)
        var commands: [String] = []
        // Throttle requires a duration. ManualSleep ignores it, and interval.step() ends the wait.
        let policy = WidgetCommandPolicy.throttle(.milliseconds(0))

        func send(_ command: String) {
            dispatcher.send(command, for: "Dimmer", policy: policy, key: "slider") { _, sent in
                commands.append(sent)
            }
        }

        send("10")
        send("20")
        send("30")
        #expect(commands == ["10"])

        await interval.step()
        #expect(commands == ["10", "30"])

        send("55")
        // The new value stays held until this interval ends.
        #expect(commands == ["10", "30"])

        await interval.step()
        #expect(commands == ["10", "30", "55"])
    }

    @Test("Cancelling a throttle drops the held value and sends the next one immediately")
    func throttleCancelDropsTheUnsentValue() {
        let dispatcher = WidgetCommandDispatcher()
        var commands: [String] = []
        let policy = WidgetCommandPolicy.throttle(.milliseconds(60))

        func send(_ command: String) {
            dispatcher.send(command, for: "Dimmer", policy: policy, key: "slider") { _, sent in
                commands.append(sent)
            }
        }

        send("10")
        send("40")
        dispatcher.cancelPending(for: "Dimmer", key: "slider")
        send("50")

        #expect(commands == ["10", "50"])
    }
}
