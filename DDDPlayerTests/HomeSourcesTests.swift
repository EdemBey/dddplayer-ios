import Foundation
import Testing
@testable import DDDPlayer

@Test func smbAddressesInDifferentForms() {
    #expect(SmbLogic.parseAddress("smb://192.168.1.5/Video/Series/Show/") == SmbAddress(host: "192.168.1.5", port: nil, share: "Video", path: "Series/Show"))
    #expect(SmbLogic.parseAddress("\\\\nas\\Movies") == SmbAddress(host: "nas", port: nil, share: "Movies", path: ""))
    #expect(SmbLogic.parseAddress("nas:4455/Movies/4K") == SmbAddress(host: "nas", port: 4455, share: "Movies", path: "4K"))
    #expect(SmbLogic.parseAddress("SMB://nas/Movies") == SmbAddress(host: "nas", port: nil, share: "Movies", path: ""))
    #expect(SmbLogic.parseAddress("smb://nas") == nil)
    #expect(SmbLogic.parseAddress("") == nil)
}

@Test func smbAddressIsFormattedBack() {
    #expect(SmbLogic.format(SmbAddress(host: "nas", port: 4455, share: "Movies", path: "4K")) == "smb://nas:4455/Movies/4K")
    #expect(SmbLogic.format(SmbAddress(host: "nas", port: nil, share: "Movies", path: "")) == "smb://nas/Movies")
}

@Test func smbAddressSurvivesALink() throws {
    let address = SmbAddress(host: "nas", port: 1445, share: "Видео", path: "Сезон 1/50% off #1?.mkv")
    let link = try #require(address.url?.absoluteString)
    #expect(SmbAddress(url: try #require(URL(string: link))) == address)
    #expect(SmbAddress(url: try #require(URL(string: "https://nas/share/1.mkv"))) == nil)
}

@Test func smbPathsInsideAShare() {
    #expect(SmbLogic.childPath("", "Series") == "Series")
    #expect(SmbLogic.childPath("Series", "S01") == "Series/S01")
    #expect(SmbLogic.parentPath("Series/S01") == "Series")
    #expect(SmbLogic.parentPath("Series") == "")
}

@Test func smbSubtitlesNextToTheVideo() {
    let names = ["Movie.mkv", "Movie.srt", "movie.ru.ass", "Movie 2.srt", "Movie.nfo", "Other.srt"]
    #expect(SmbLogic.subtitlesFor(videoName: "Movie.mkv", fileNames: names) == ["movie.ru.ass", "Movie.srt"])
}

@Test func folderShowsFoldersAndVideosNaturallySorted() {
    let entries = [
        FileEntry(name: "Серия 10.mkv", path: "10", isDirectory: false, size: 2048),
        FileEntry(name: ".hidden", path: "h", isDirectory: false, size: 0),
        FileEntry(name: "Серия 2.mkv", path: "2", isDirectory: false, size: 0),
        FileEntry(name: "notes.txt", path: "n", isDirectory: false, size: 0),
        FileEntry(name: "Season 2", path: "s2", isDirectory: true, size: 0),
        FileEntry(name: "list.m3u", path: "l", isDirectory: false, size: 0),
        FileEntry(name: "Season 1", path: "s1", isDirectory: true, size: 0),
    ]
    let visible = FileBrowserLogic.visibleEntries(entries)
    #expect(visible.map(\.name) == ["Season 1", "Season 2", "list.m3u", "Серия 2.mkv", "Серия 10.mkv"])
    #expect(FileBrowserLogic.formatSize(734, units: ["B", "KB", "MB", "GB"]) == "734 B")
    #expect(FileBrowserLogic.formatSize(13_107_200, units: ["B", "KB", "MB", "GB"]) == "12.5 MB")
    #expect(FileBrowserLogic.formatSize(1024, units: ["B", "KB", "MB", "GB"]) == "1.0 KB")
}

@Test func homeTimeAndUrlLabels() {
    #expect(HomeLogic.formatTime(41 * 60 + 20) == "41:20")
    #expect(HomeLogic.formatTime(3600 + 52 * 60) == "1:52:00")
    #expect(HomeLogic.progressLabel(position: 0, duration: 100) == "")
    #expect(HomeLogic.progressLabel(position: 100, duration: 7200) == "1:40 / 2:00:00")
    #expect(HomeLogic.normalizeStreamUrl("  example.com/a.mkv ") == "http://example.com/a.mkv")
    #expect(HomeLogic.normalizeStreamUrl("https://example.com/a.mkv") == "https://example.com/a.mkv")
    #expect(HomeLogic.defaultStreamTitle("http://example.com/dir/film.mkv") == "film.mkv")
    #expect(HomeLogic.defaultStreamTitle("http://example.com/") == "example.com")
    #expect(HomeLogic.defaultPlaylistName("http://example.com:8080/get.php?x=1") == "example.com")
    #expect(HomeLogic.parseDlnaSource("http://host/desc.xml\n0")?.location == "http://host/desc.xml")
    #expect(HomeLogic.parseDlnaSource("http://host/desc.xml\n0")?.objectId == "0")
    #expect(HomeLogic.parseDlnaSource("broken") == nil)
}

@Test func dlnaDeviceDescriptionAndBrowseResponse() throws {
    let description = """
        <?xml version="1.0"?>
        <root xmlns="urn:schemas-upnp-org:device-1-0">
          <device>
            <friendlyName>Living Room NAS</friendlyName>
            <serviceList><service>
              <serviceType>urn:schemas-upnp-org:service:ContentDirectory:1</serviceType>
              <controlURL>/upnp/control/ContentDirectory</controlURL>
            </service></serviceList>
          </device>
        </root>
        """
    let server = try #require(DlnaLogic.parseDeviceDescription(description, location: "http://192.168.1.5:8200/rootDesc.xml"))
    #expect(server.name == "Living Room NAS")
    #expect(server.controlUrl == "http://192.168.1.5:8200/upnp/control/ContentDirectory")

    let soap = """
        <?xml version="1.0"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/">
          <s:Body><u:BrowseResponse xmlns:u="urn:schemas-upnp-org:service:ContentDirectory:1">
            <Result>&lt;DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/"&gt;
              &lt;container id="7"&gt;&lt;dc:title&gt;Movies&lt;/dc:title&gt;&lt;/container&gt;
              &lt;item id="9"&gt;&lt;dc:title&gt;Film&lt;/dc:title&gt;
                &lt;res protocolInfo="http-get:*:video/x-matroska:*" size="12345"&gt;http://192.168.1.5/film.mkv&lt;/res&gt;
                &lt;res protocolInfo="http-get:*:text/srt:*"&gt;http://192.168.1.5/film.srt&lt;/res&gt;
              &lt;/item&gt;
              &lt;item id="10"&gt;&lt;dc:title&gt;Song&lt;/dc:title&gt;&lt;res protocolInfo="http-get:*:audio/mpeg:*"&gt;http://x/a.mp3&lt;/res&gt;&lt;/item&gt;
            &lt;/DIDL-Lite&gt;</Result>
            <NumberReturned>3</NumberReturned><TotalMatches>3</TotalMatches>
          </u:BrowseResponse></s:Body>
        </s:Envelope>
        """
    let result = try #require(DlnaLogic.parseBrowseResponse(soap))
    #expect(result.numberReturned == 3 && result.totalMatches == 3)
    #expect(result.entries.count == 2)
    #expect(result.entries[0].isContainer && result.entries[0].title == "Movies" && result.entries[0].id == "7")
    #expect(result.entries[1].url == "http://192.168.1.5/film.mkv")
    #expect(result.entries[1].size == 12345)
    #expect(result.entries[1].subtitleUrls == ["http://192.168.1.5/film.srt"])

    let ssdp = "HTTP/1.1 200 OK\r\nCACHE-CONTROL: max-age=1800\r\nLOCATION: http://192.168.1.5:8200/rootDesc.xml\r\nST: upnp:rootdevice\r\n\r\n"
    #expect(DlnaLogic.parseLocation(ssdp) == "http://192.168.1.5:8200/rootDesc.xml")
    #expect(DlnaLogic.searchRequest().contains("ST: urn:schemas-upnp-org:device:MediaServer:1"))
    #expect(DlnaLogic.browseRequest(objectId: "0").contains("<ObjectID>0</ObjectID>"))
}
