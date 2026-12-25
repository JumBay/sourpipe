import XCTest
@testable import SourPipeCore

final class VoiceRequestTests: XCTestCase {
    private let summer = LocalPlaylist(name: "Été 2026", items: [
        InfoItem(type: .stream, serviceId: 0, url: "u", name: "n")])

    private func request(_ names: String?..., isPlaylist: Bool = false) -> VoiceRequest {
        VoiceRequest(names: names, isPlaylist: isPlaylist,
                     playlists: [LocalPlaylist(name: "Empty"), summer])
    }

    func testSearch() {
        XCTAssertEqual(request("Around the World", "Daft Punk"), .search("Around the World Daft Punk"))
        XCTAssertEqual(request("Daft Punk", "daft punk", nil), .search("Daft Punk"), "said once")
        XCTAssertEqual(request(nil, " "), .resume)
    }

    func testOwnLists() {
        XCTAssertEqual(request("ete 2026"), .playlist(summer.id))
        XCTAssertEqual(request("Playlist été 2026"), .playlist(summer.id))
        XCTAssertEqual(request("été", isPlaylist: true), .playlist(summer.id))
        XCTAssertEqual(request("été"), .search("été"), "a song's name may be part of a playlist's")
        XCTAssertEqual(request("Empty"), .search("Empty"))
        XCTAssertEqual(request("mes téléchargements"), .downloads)
    }
}
