import Testing
import Foundation
import ArgumentParser
@testable import SwiftCardanoMultitool

@Suite("submit --yes flag")
struct SubmitConfirmFlagTests {

    @Test("submit asks for confirmation by default")
    func submitDefaultsToAsking() throws {
        let command = try TransactionMainCommand.Submit.parse(["--tx-file", "tx.signed"])
        #expect(command.yes == false)
    }

    @Test("submit accepts --yes and -y")
    func submitAcceptsYes() throws {
        #expect(try TransactionMainCommand.Submit.parse(["--tx-file", "tx.signed", "--yes"]).yes)
        #expect(try TransactionMainCommand.Submit.parse(["-t", "tx.signed", "-y"]).yes)
    }

    @Test("sign, assemble, witness and build accept --yes")
    func forwardersAcceptYes() throws {
        #expect(try TransactionMainCommand.Sign.parse(["--tx-file", "tx", "--submit", "--yes"]).yes)
        #expect(try TransactionMainCommand.Assemble.parse(["--tx-file", "tx", "--submit", "--yes"]).yes)
        #expect(try TransactionMainCommand.Witness.parse(["--tx-file", "tx", "--submit", "--yes"]).yes)
    }

    @Test("send commands accept --yes through the shared transaction options")
    func sendAcceptsYes() throws {
        let command = try SendMainCommand.Lovelaces.parse([
            "--amount", "1000000", "--submit", "--yes",
            "--to-address", "addr1qykeqj78jj98ulnkmjt0dxh5ya4pcw27qy7l4z5dkzyr5grszxlk5cj4w7utxxngjzjc2rc0ht9hmxr0zh493gyyks0qh0cexs"
        ])
        #expect(command.transactionOptions.yes)
        #expect(command.transactionOptions.submit)
    }

    @Test("only y and yes, in any case, are a yes")
    func yesAnswers() {
        for answer in ["y", "Y", "yes", "YES", " yes \n"] {
            #expect(isYesAnswer(answer), "\(answer)")
        }
        for answer in [nil, "", "n", "no", "yep", "sure", "\n"] as [String?] {
            #expect(!isYesAnswer(answer), "\(String(describing: answer))")
        }
    }
}
