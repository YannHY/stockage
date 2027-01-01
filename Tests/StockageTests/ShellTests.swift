import Foundation
import os
import Testing
@testable import StockageCore

/// Harmless commands only: nothing is read from or removed on disk.
@Suite struct ShellTests {
    @Test func readsBothOutputsWhenErrorsFillThePipe() throws {
        // `Shell.run` is synchronous, so `.timeLimit` could not interrupt it:
        // run it aside and give up on it after 10 seconds.
        let result = OSAllocatedUnfairLock<Shell.Output?>(initialState: nil)
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let output = Shell.run("/bin/sh", ["-c", "head -c 200000 /dev/zero >&2; echo fini"])
            result.withLock { $0 = output }
            done.signal()
        }
        try #require(done.wait(timeout: .now() + 10) == .success, "Shell.run est bloqué")
        let output = try #require(result.withLock { $0 })
        #expect(output.succeeded)
        #expect(output.stdout == "fini\n")
        #expect(output.stderr.utf8.count == 200_000)
    }
}
