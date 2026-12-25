import XCTest
@testable import SourPipeCore

final class HLSMasterTests: XCTestCase {
    private let base = URL(string: "https://x/a/master.m3u8")!

    func testPicksTheBestAudioAndItsDefaultLanguage() {
        let text = """
        #EXTM3U
        #EXT-X-MEDIA:URI="https://x/low.m3u8",TYPE=AUDIO,GROUP-ID="233",NAME="Default",DEFAULT=YES
        #EXT-X-MEDIA:URI="dub.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="English, dubbed",DEFAULT=NO
        #EXT-X-MEDIA:URI="high.m3u8",TYPE=AUDIO,GROUP-ID="234",NAME="Default",DEFAULT=YES
        #EXT-X-STREAM-INF:BANDWIDTH=9000000,CODECS="vp09.00,mp4a.40.5",AUDIO="233"
        v1.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=700000,CODECS="avc1.4D401E,mp4a.40.2",AUDIO="234"
        v2.m3u8
        """
        XCTAssertEqual(HLSMaster.audio(in: text, base: base)?.absoluteString, "https://x/a/high.m3u8")
    }

    func testNoAudioOfItsOwn() {
        XCTAssertNil(HLSMaster.audio(in: "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nv.m3u8", base: base))
        XCTAssertNil(HLSMaster.audio(in: "#EXTM3U\n#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\"", base: base))
    }
}
