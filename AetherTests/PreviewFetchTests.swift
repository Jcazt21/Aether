import Foundation
import HiFiClient
import Testing
@testable import Aether

@Suite struct PreviewFetchTests {
    private func response(_ status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: URL(string: "https://fake/1")!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }

    @Test func httpErrorsAreNotTreatedAsAudio() {
        #expect(throws: HiFiError.http(503)) { try PlayerModel.segmentBytes(Data([1]), response(503)) }
    }

    @Test func successfulResponsesPassThrough() throws {
        #expect(try PlayerModel.segmentBytes(Data([1, 2]), response(200)) == [1, 2])
    }
}
