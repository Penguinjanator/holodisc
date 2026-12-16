import Foundation
import Testing
@testable import HoloDiscCore

struct BurnReportDraftTests {
    @Test func receiptStaysOutOfTheRequestAndRoundTripsInTheFragment() throws {
        let details = """
        HoloDisc 2.2.5 · macOS 27.3
        Drive: MATSHITA BD-MLT · Firmware: 1.0
        Disc: DVD+R · Media ID: CMC MAG
        Requested: 2× · Clusters: 128/128
        Drive speed (start/end): 2700/2700 kB/s
        Completed · Verified sectors: 2
        """
        let draft = BurnReportDraft(details: details, feedback: .rings)
        let url = draft.url(includingDetails: true)
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "https" && parts.host == "www.holodisc.app")
        #expect(parts.path == "/report")
        #expect(parts.query == "result=rings")
        #expect(parts.fragment == "details=" + details)
        #expect(parts.percentEncodedFragment?.contains("DVD%2BR") == true)
        #expect(draft.url(includingDetails: false).absoluteString == "https://www.holodisc.app/report?result=rings")
    }

    @Test func summaryDescribesTheSanitizedReceiptEvenAfterAnIncompleteProbe() {
        let draft = BurnReportDraft(details: """
        Drive: unknown  · Firmware: unknown
        Disc: DVD+R · Media ID: CMC MAG
        Requested: 2× · Clusters: 128/128
        Selected writer: LG WH14NS40 · Firmware: 1.03
        """)
        #expect(draft.setupSummary == "LG WH14NS40 · DVD+R · 2×")
        let privateDraft = BurnReportDraft(details: "Drive: Serial ABC123\nDisc: unknown\nRequested: /Users/QA")
        #expect(privateDraft.setupSummary.isEmpty)
    }

    @Test func handoffKeepsOnlyDriveErrorTokensAndExcludesPrivateFields() {
        let draft = BurnReportDraft(details: """
        Failed during: Finalize disc
        Error: CLOSE SESSION failed — SCSI sense 5/72/03, incomplete track (private-name.iso)
        Error: cannot access /Users/person/Documents/private-name.iso
        Project: Confidential
        Selected writer: Serial ABC123
        Drive: \\Users\\name
        Disc: person@example.com
        """, failed: true)
        #expect(draft.details == "Failed during: Finalize disc\nError: CLOSE SESSION · 5/72/03 · incomplete track")
        #expect(draft.url(includingDetails: true).query == "result=failed")
    }

    @Test func neverInferVisibleSuccessFromWriteOrReadback() {
        let details = "Completed · Verified sectors: 2"
        var draft = BurnReportDraft(details: details)
        #expect(draft.url(includingDetails: true).query == nil)
        draft.feedback = .noneVisible
        #expect(draft.url(includingDetails: true).query == "result=blank")
        #expect(BurnReportDraft(entry: nil, fallback: details, rings: true).url(includingDetails: true).query == "result=rings")
        #expect(BurnReportDraft(entry: nil).url(includingDetails: true).absoluteString == "https://www.holodisc.app/report")
    }

    @Test func boundTheHandoffEvenForOversizeLegacyReceipts() {
        let draft = BurnReportDraft(details: String(repeating: "Requested: 2× · Clusters: 128/128\n", count: 100))
        #expect(draft.details.count == 1500)
    }
}
