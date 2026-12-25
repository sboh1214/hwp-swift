@testable import CoreHwp
import Foundation
import Nimble
import XCTest
#if canImport(FoundationXML)
    import FoundationXML
#endif

/// 스캐너는 읽기 경로의 `XMLParser`와 같은 문서를 보아야 한다 — 어긋나면 편집이 모델과
/// 다른 자리를 고친다.
final class HwpxMarkupScannerTests: XCTestCase {
    func testEventsMatchXMLParserOnEveryFixturePart() throws {
        var partCount = 0
        for (id, data) in try HwpxEditingSupport.documents() {
            for (name, content) in try HwpxEditingSupport.entries(of: data)
                where name.hasSuffix(".xml") || name.hasSuffix(".hpf") || name.hasSuffix(".rdf")
            {
                partCount += 1
                let expected = try XMLParserEvents.events(of: content)
                let actual = try Self.events(of: content)
                expect(actual == expected).to(beTrue(), description: "\(id)/\(name)")
            }
        }
        expect(partCount) >= 340
    }

    func testTokensTileTheInput() throws {
        for (id, data) in try HwpxEditingSupport.documents() {
            let content = try HwpxEditingSupport.entries(of: data)["Contents/section0.xml"]
            let bytes = try [UInt8](XCTUnwrap(content))
            var scanner = HwpxMarkupScanner(bytes)
            var position = 0
            while let token = try scanner.next() {
                expect(token.range.lowerBound).to(equal(position), description: id)
                position = token.range.upperBound
            }
            expect(position).to(equal(bytes.count), description: id)
        }
    }

    func testEntitiesLineEndingsAndNamespacesMatchXMLParser() throws {
        let documents = [
            "<a>&amp;&lt;&gt;&quot;&apos;&#65;&#x1F600;&#10;&#13;x</a>",
            "<a>one\r\ntwo\rthree\n</a>",
            "<a b='1\t2\n3&#10;4&quot;' c=\"it's\"/>",
            "<p:a xmlns:p=\"u1\"><p:b xmlns:p=\"u2\"/><p:c/><d xmlns=\"u3\"><e/></d><f/></p:a>",
            "\u{FEFF}<?xml version=\"1.0\"?><!-- head --><a ><b  x = \"1\" /></a >\n",
            "<a>가나<![CDATA[<b>&amp;]]>다<!-- c -->라<?pi data?>마</a>",
            "<한글 속성='값'>각</한글>",
        ]
        for document in documents {
            let data = Data(document.utf8)
            let expected = try XMLParserEvents.events(of: data)
            expect(try Self.events(of: data)).to(equal(expected), description: document)
        }
        // 접두사 이름이 빠진 선언은 기본 이름공간 선언이 아니다.
        let nameless = Data("<a xmlns=\"u1\"><b xmlns:=\"u2\"/></a>".utf8)
        for events in try [Self.events(of: nameless), XMLParserEvents.events(of: nameless)] {
            expect(events.compactMap(\.namespaceURI)) == ["u1", "u1"]
        }
    }

    func testMalformedMarkupThrows() {
        let documents = [
            "", "text", "<a>", "<a></b>", "</a>", "<a", "<a b>", "<a b=1/>", "<a b=\"1/>",
            "<a b=\"1\" b=\"2\"/>", "<a b=\"1\"c=\"2\"/>", "<a>&unknown;</a>", "<a>&#0;</a>",
            "<a>&#xD800;</a>", "<a>& b</a>", "<a>&amp</a>", "<a>]]></a>", "<a>\u{1}</a>",
            "<p:a/>", "<a/><b/>", "<a/>tail", "<!DOCTYPE a><a/>", "<a b=\"<\"/>", "<!-- <a/>",
            "<a><![CDATA[</a>", "<a>&#+5;</a>",
            "<p:1a xmlns:p=\"u\"/>", "<p::a xmlns:p=\"u\"/>", "<p:a:b xmlns:p=\"u\"/>",
            "<p: xmlns:p=\"u\"/>", "<:a xmlns=\"u\"/>",
            "<p:a xmlns:p=\"u\"><p:b xmlns:p=\"\"/></p:a>",
        ]
        for document in documents {
            expect { try Self.events(of: Data(document.utf8)) }
                .to(throwError(), description: document)
        }
    }

    /// 속성끼리 하나씩 비교하던 때는 이 크기에 10초가 걸렸다.
    func testTagsWithManyAttributesTakeLinearTime() throws {
        let attributes = (0 ..< 8000).map { " a\($0)=\"\"" }.joined()
        let start = Date()
        expect(try Self.events(of: Data("<a\(attributes)/>".utf8)).count) == 2
        expect(Date().timeIntervalSince(start)) < 3
        // 속성이 많을 때도 겹친 이름은 거부한다.
        for repeated in ["a0", "a7999"] {
            let document = "<a\(attributes) \(repeated)=\"\"/>"
            expect { try Self.events(of: Data(document.utf8)) }.to(throwError())
        }
    }

    func testInvalidUTF8Throws() {
        let invalid: [[UInt8]] = [
            [0xC0, 0x80], [0xE0, 0x80, 0x80], [0xED, 0xA0, 0x80], [0xF5, 0x80, 0x80, 0x80],
            [0x80], [0xE3, 0x81], [0xEF, 0xBF, 0xBF],
        ]
        for bytes in invalid {
            let data = Data("<a>".utf8) + Data(bytes) + Data("</a>".utf8)
            expect { try Self.events(of: data) }.to(throwError(), description: "\(bytes)")
        }
    }

    func testDepthIsBounded() {
        let deep = String(repeating: "<a>", count: 600) + String(repeating: "</a>", count: 600)
        expect { try Self.events(of: Data(deep.utf8)) }.to(throwError(errorType: HwpEditError.self))
    }

    private static func events(of data: Data) throws -> [XMLParserEvents.Event] {
        var walker = HwpxMarkupWalker([UInt8](data))
        var events: [XMLParserEvents.Event] = []
        var text = ""
        var rootCount = 0
        func flush() {
            if !text.isEmpty {
                events.append(.text(text))
                text = ""
            }
        }
        while let event = try walker.next() {
            switch event {
            case let .start(element):
                flush()
                rootCount += walker.depth == 1 ? 1 : 0
                var attributes: [String: String] = [:]
                for attribute in element.token.attributes
                    where HwpxMarkup.declaredPrefix(attribute, in: walker.bytes) == nil
                {
                    let name = String(decoding: walker.bytes[attribute.name], as: UTF8.self)
                    attributes[name] = try HwpxMarkupText.attributeValue(
                        in: attribute.value, of: walker.bytes
                    )
                }
                events.append(.start(
                    name: element.localName, uri: element.namespaceURI, attributes: attributes
                ))
            case .end:
                flush()
                events.append(.end)
            case let .content(token):
                try HwpxSectionOutline.checkOutsideRoot(token, walker: walker)
                guard walker.depth > 0 else {
                    continue
                }
                if token.kind == .text {
                    text += try HwpxMarkupText.text(in: token.range, of: walker.bytes)
                } else if token.kind == .cdata {
                    text += String(
                        decoding: walker.bytes[token.range].dropFirst(9).dropLast(3), as: UTF8.self
                    )
                }
            }
        }
        guard rootCount == 1 else {
            throw HwpxMarkupScanner.malformed("\(rootCount) root elements", at: 0)
        }
        return events
    }
}

/// `XMLParser`가 낸 사건 기록. 이어진 텍스트는 하나로 합친다.
private final class XMLParserEvents: NSObject, XMLParserDelegate {
    enum Event: Equatable {
        case start(name: String, uri: String, attributes: [String: String])
        case text(String)
        case end

        var namespaceURI: String? {
            guard case let .start(_, uri, _) = self else {
                return nil
            }
            return uri
        }
    }

    private var events: [Event] = []
    private var text = ""

    static func events(of data: Data) throws -> [Event] {
        let delegate = XMLParserEvents()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = delegate
        guard parser.parse() else {
            throw parser.parserError ?? HwpEditError.unsupportedContent("XMLParser failed")
        }
        return delegate.events
    }

    private func flush() {
        if !text.isEmpty {
            events.append(.text(text))
            text = ""
        }
    }

    func parser(
        _: XMLParser, didStartElement elementName: String, namespaceURI: String?,
        qualifiedName _: String?, attributes: [String: String]
    ) {
        flush()
        events.append(.start(
            name: elementName, uri: namespaceURI ?? "",
            attributes: attributes.filter { !$0.key.hasPrefix("xmlns") }
        ))
    }

    func parser(
        _: XMLParser, didEndElement _: String, namespaceURI _: String?, qualifiedName _: String?
    ) {
        flush()
        events.append(.end)
    }

    func parser(_: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_: XMLParser, foundCDATA block: Data) {
        text += String(decoding: block, as: UTF8.self)
    }
}
