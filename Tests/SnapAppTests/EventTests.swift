import AppKit
import SnapCore
import os
import Testing
@testable import SnapAPIApp

/// BuBuCode with Apple events, played by a closure that sees the real event and builds a real reply.
@Suite struct BuBuCodeTests {
    private func reply(_ fill: (NSAppleEventDescriptor) -> Void) -> NSAppleEventDescriptor {
        let r = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEAnswer), targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        fill(r)
        return r
    }

    private func result(_ text: String?) -> NSAppleEventDescriptor {
        reply { r in
            let record = NSAppleEventDescriptor.record()
            if let text { record.setDescriptor(.init(string: text), forKeyword: EventCode.text) }
            record.setDescriptor(.init(string: "QR"), forKeyword: EventCode.code("Symb"))
            r.setParam(record, forKeyword: EventCode.direct)
        }
    }

    private func scanner(_ send: @escaping @Sendable (NSAppleEventDescriptor, TimeInterval) throws -> NSAppleEventDescriptor) -> BuBuCode { BuBuCode(send: send, launch: {}) }

    @Test func theEventIsTheAgreedOne() async throws {
        nonisolated(unsafe) let answer = result("  4006381333931\n")
        let seen = OSAllocatedUnfairLock<[String]>(initialState: [])
        let text = try await scanner { event, timeout in
            #expect(!Thread.isMainThread)
            let parts = [EventCode.text(event.eventClass), EventCode.text(event.eventID), String(decoding: event.attributeDescriptor(forKeyword: EventCode.code("addr"))?.data ?? Data(), as: UTF8.self),
                                  "\(event.paramDescriptor(forKeyword: EventCode.code("TmOt"))?.doubleValue ?? 0)", "\(timeout)"]
            seen.withLock { $0 = parts }
            return answer
        }.scan()
        #expect(text == "  4006381333931\n")
        #expect(seen.withLock { $0 } == ["BuBu", "Scan", "com.fermium.bubucode", "60.0", "70.0"])
    }

    /// BuBuCode can answer with its own record type or with a plain record.
    @Test func theAnswerIsReadByKeyWhateverItsType() throws {
        let typed = result("QR text")
        let record = try #require(typed.paramDescriptor(forKeyword: EventCode.direct)?.coerce(toDescriptorType: EventCode.code("ScRs")))
        #expect(record.descriptorType == EventCode.code("ScRs"))
        typed.setParam(record, forKeyword: EventCode.direct)
        #expect(try BuBuCode.read(typed) == "QR text")
        #expect(try BuBuCode.read(result("plain")) == "plain")
    }

    @Test(arguments: [(-128, "x", ScanError.cancelled), (-1712, "x", .timedOut), (1001, "x", .busy), (1002, "Allow the camera for BuBuCode.", .refused("Allow the camera for BuBuCode")), (1000, "Broken", .refused("Broken"))])
    func itsErrorsAreUnderstood(_ number: Int, _ text: String, _ expected: ScanError) async {
        nonisolated(unsafe) let answer = reply {
            $0.setParam(.init(int32: Int32(number)), forKeyword: EventCode.errorNumber)
            $0.setParam(.init(string: text), forKeyword: EventCode.errorText)
        }
        await #expect(throws: expected) { try await scanner { _, _ in answer }.scan() }
    }

    @Test(arguments: [(-1743, ScanError.notAllowed), (-1712, .timedOut), (-1708, .tooOld), (-600, .didNotStart)])
    func macOSErrorsAreUnderstood(_ number: Int, _ expected: ScanError) async {
        await #expect(throws: expected) { try await scanner { _, _ in throw NSError(domain: NSOSStatusErrorDomain, code: number) }.scan() }
    }

    @Test func aMissingAppOrAnEmptyAnswerIsAnError() async {
        nonisolated(unsafe) let empty = result(nil), blank = reply { _ in }
        await #expect(throws: ScanError.notInstalled) { try await BuBuCode(send: { _, _ in empty }, launch: { throw ScanError.notInstalled }).scan() }
        await #expect(throws: ScanError.refused("BuBuCode sent no text")) { try await scanner { _, _ in empty }.scan() }
        await #expect(throws: ScanError.refused("BuBuCode sent no text")) { try await scanner { _, _ in blank }.scan() }
    }
}
