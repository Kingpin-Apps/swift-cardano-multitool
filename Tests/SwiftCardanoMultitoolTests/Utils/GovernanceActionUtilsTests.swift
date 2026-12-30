import Foundation
import Testing
import SwiftCardanoChain
import SwiftCardanoCore
@testable import SwiftCardanoMultitool

@Suite("GovernanceActionUtils")
struct GovernanceActionUtilsTests {

    @Test("govActionIdSummary prints summary for a valid GovActionID without throwing")
    func summaryDoesNotThrow() throws {
        let txHashHex = String(repeating: "a", count: 64)
        guard let id = GovActionID(argument: "\(txHashHex)#0") else {
            Issue.record("Failed to build GovActionID from test fixture")
            return
        }
        try govActionIdSummary(govActionID: id)
    }

    @Test("govActionIdSummary handles a non-zero index")
    func summaryHandlesNonZeroIndex() throws {
        let txHashHex = String(repeating: "b", count: 64)
        guard let id = GovActionID(argument: "\(txHashHex)#42") else {
            Issue.record("Failed to build GovActionID from test fixture")
            return
        }
        try govActionIdSummary(govActionID: id)
    }
}

@Suite("Epochs that do not fit in an Int")
struct LargeEpochTests {

    @Test("a governance action that expires at the largest epoch is shown")
    func governanceAction() throws {
        let id = GovActionID(transactionID: TransactionId(payload: Data(repeating: 1, count: 32)), govActionIndex: 0)
        let idJSON = String(decoding: try JSONEncoder().encode(id), as: UTF8.self)
        let info = try JSONDecoder().decode(
            GovActionInfo.self,
            from: Data(#"{"govActionId":\#(idJSON),"expiresAfter":18446744073709551615}"#.utf8)
        )
        try govActionInfoSummary(info: info, currentEpoch: 5, context: MockChainContext())
    }

    @Test("sums stop at the largest value")
    func clampedSum() {
        #expect(UInt64.max.addingClamped(1) == .max)
        #expect(Int.min.addingClamped(-1) == .min)
        #expect(5.addingClamped(-7) == -2)
    }

    @Test("an operational certificate with a huge start period is out of range")
    func kesInterval() {
        #expect(!OpCertUtils.checkKESInterval(
            onDiskKESStart: .max, currentKESPeriod: 10, maxKESEvolutions: 62,
            slotsPerKESPeriod: 129_600, slotLength: 1, currentSlot: 1_296_000
        ))
    }
}
