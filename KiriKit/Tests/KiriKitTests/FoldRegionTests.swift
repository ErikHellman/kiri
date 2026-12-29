import Foundation
import Testing
@testable import KiriKit

/// The lines that can fold in each format, as "header-last" with lines from 0.
struct FoldRegionTests {
    private func folds(_ text: String, _ style: FoldStyle) -> [String] {
        FoldRegion.find(in: text as NSString, style: style).map { "\($0.line)-\($0.last)" }
    }

    @Test func languages() {
        #expect(Language.json.folding == .json)
        #expect(Language.detect(fileName: "compose.yml").folding == .yaml)
        #expect(Language.detect(fileName: "Info.plist").folding == .xml)
        #expect(Language.detect(fileName: "main.tf").folding == .hcl)
        #expect(Language.swift.folding == nil)
        #expect(Language.plainText.folding == nil)
        #expect(Language.markdown.folding == nil)
    }

    @Test func jsonObjectsAndArrays() {
        let text = """
        {
          "a": {
            "b": 1
          },
          "list": [
            1,
            { "in": "one line" },
            [
              2
            ]
          ],
          "empty": {
          }
        }
        """
        #expect(folds(text, .json) == ["0-12", "1-2", "4-9", "7-8"])
    }

    @Test func oneRegionForALineTheLongest() {
        #expect(folds("[{\n1\n}, {\n2\n}\n]", .json) == ["0-4", "2-3"])
        #expect(folds("{\"a\": [\n1\n],\n\"b\": 2\n}", .json) == ["0-3"])
    }

    @Test func bracketsInStringsAndComments() {
        #expect(folds("{\n\"}\": \"\\\"}{[\",\n// }\n/* } */\n'}': 1\n}", .json) == ["0-4"])
        #expect(folds("{\n/* a\nb\nc */\n}", .json) == ["0-3", "1-2"])
        // A quote that isn't closed yet ends with its line.
        #expect(folds("{\n\"a: 1,\n\"b\": {\n1\n}\n}", .json) == ["0-4", "2-3"])
    }

    @Test func bracketsThatDoNotMatch() {
        #expect(folds("{\n\"a\": [\n1\n}", .json) == ["0-2"])
        #expect(folds("]\n}\n{\n1\n}", .json) == ["2-3"])
        #expect(folds("{\n1\n", .json).isEmpty)
        #expect(folds("", .json).isEmpty)
    }

    @Test func yaml() {
        let text = """
        # head
        version: 3
        services:
          web:
            image: x
            ports:
            - "80:80"
            - "443:443"
            # a port more

          # about db
          db:
            image: y

        # volumes are last
        volumes:
        - name: a
          size: 1
        - name: b
        ---
        next: |
          some
            text
        """
        #expect(folds(text, .yaml) == ["2-12", "3-8", "5-7", "11-12", "15-18", "16-17", "20-22", "21-22"])
    }

    @Test func yamlItemsAndEnds() {
        #expect(folds("- a:\n    b: 1\n  c: 2\n- d", .yaml) == ["0-2"])
        #expect(folds("a:\n-\n  b: 1\n--- \nc: 1", .yaml) == ["0-2", "1-2"])
        #expect(folds("a:\n  b: 1\n", .yaml) == ["0-1"])
        #expect(folds("a: 1\nb: 2", .yaml).isEmpty)
        #expect(folds("a:\n  - -1\n  - --x\n", .yaml) == ["0-2"])
    }

    @Test func toml() {
        let text = """
        title = "x"
        [package]
        name = "[no]"
        list = [
          "a", # ]
          'b\\',
        ]

        # about the next
        [[bin]]
        text = \"\"\"
        [not a table]
        \"\"\"
        [empty]
        """
        #expect(folds(text, .toml) == ["1-6", "3-5", "9-12", "10-11"])
    }

    @Test func ini() {
        #expect(folds("a=1\n[one]\nb=it's {\n; c\n\n[two]\nd=2\n", .ini) == ["1-2", "5-6"])
        #expect(folds("a=1\nb=2", .ini).isEmpty)
    }

    @Test func hcl() {
        let text = """
        resource "a" "b" {
          tags = {
            x = "${y}"
          }
          script = <<-EOF
            if [ 1 ]; then {
            EOFX
          EOF
          # }
          n = 1 // }
        }
        """
        #expect(folds(text, .hcl) == ["0-9", "1-2", "4-6"])
        #expect(folds("a = <<EOF\nb", .hcl).isEmpty)
    }

    @Test func xml() {
        let text = """
        <?xml version="1.0"?>
        <!DOCTYPE plist [
          <!ENTITY a "b">
        ]>
        <plist>
          <!-- a <dict>
               b
          -->
          <dict
             a="x>y">
            <key>K</key>
            <empty/>
            <![CDATA[ </dict> ]]>
            <ns:list>
              <br />
            </ns:list>
          </dict>
        </plist>
        """
        #expect(folds(text, .xml) == ["4-16", "5-6", "8-15", "13-14"])
        #expect(folds("<a>\n<b>\nx\n</a>", .xml) == ["0-2"])
        #expect(folds("<a>\n<b x=\"\n<c/>\n</b>\n</a>", .xml) == ["0-3", "1-2"])
    }

    @Test func whereTheTextIsReadInPieces() {
        // Comments, strings and tags across the ends of the pieces.
        let row = "{\"k\": \"a\\\"b\"}, /* x */ // y\n"
        let count = 3 * FoldScanner.piece / row.utf16.count
        #expect(folds("[\n" + String(repeating: row, count: count) + "]", .json) == ["0-\(count)"])
        let item = "<item a='1'><b/><!-- c --></item>\n"
        let items = 3 * FoldScanner.piece / item.utf16.count
        #expect(folds("<r>\n" + String(repeating: item, count: items) + "</r>", .xml) == ["0-\(items)"])
    }

    @Test func tooDeep() {
        let open = String(repeating: "[\n", count: FoldScanner.deepest + 10)
        #expect(folds(open + String(repeating: "]\n", count: 10), .json).isEmpty)
    }

    @Test func whatFoldFolds() {
        let regions = [FoldRegion(line: 0, last: 9), FoldRegion(line: 1, last: 4), FoldRegion(line: 2, last: 3), FoldRegion(line: 6, last: 8)]
        func fold(_ line: Int, folded: [Int] = []) -> Int? {
            FoldRegion.toFold(at: line, in: regions) { folded.contains($0.line) }?.line
        }
        #expect(fold(2) == 2)
        #expect(fold(3) == 2)
        #expect(fold(4) == 1)
        #expect(fold(5) == 0)
        #expect(fold(2, folded: [2]) == 1)
        #expect(fold(2, folded: [2, 1, 0]) == nil)
        #expect(fold(10) == nil)
        #expect(FoldRegion.starting(on: 6, in: regions)?.last == 8)
        #expect(FoldRegion.starting(on: 5, in: regions) == nil)
        #expect(FoldRegion.starting(on: 11, in: regions) == nil)
    }

    @Test func foldAllLeavesTheOutermostOpen() {
        func all(_ regions: [FoldRegion]) -> [Int] { FoldRegion.toFoldAll(in: regions).map(\.line) }
        let inner = [FoldRegion(line: 1, last: 4), FoldRegion(line: 2, last: 3), FoldRegion(line: 6, last: 8)]
        #expect(all([FoldRegion(line: 0, last: 9)] + inner) == [1, 2, 6])
        #expect(all(inner) == [1, 2, 6])
        // <plist><dict>…</dict></plist>
        #expect(all([FoldRegion(line: 0, last: 11), FoldRegion(line: 1, last: 10)] + [FoldRegion(line: 2, last: 3), FoldRegion(line: 5, last: 6)]) == [2, 5])
        #expect(all([FoldRegion(line: 0, last: 9)]) == [0])
        #expect(all([]).isEmpty)
    }

    @Test(arguments: [FoldStyle.json, .yaml, .xml, .toml]) func aLargeTextIsQuick(_ style: FoldStyle) {
        let record = switch style {
        case .json: "  {\n    \"id\": 12345,\n    \"name\": \"some name\",\n    \"tags\": [\n      1\n    ]\n  },\n"
        case .yaml: "- id: 12345\n  name: some name\n  tags:\n    - a\n    - b\n"
        case .xml: "  <item id=\"1\">\n    <name>some name</name>\n    <tags>\n      <a/>\n    </tags>\n  </item>\n"
        default: "[[item]]\nid = 12345\nname = \"some name\"\ntags = [\n  1\n]\n"
        }
        let text = NSString(string: String(repeating: record, count: 20_000))
        let clock = ContinuousClock()
        var found = 0
        let time = clock.measure { found = FoldRegion.find(in: text, style: style).count }
        #expect(found == 40_000)
        // (1.5 MB in a debug build; a release build is many times faster.)
        #expect(time < timeLimit(.seconds(3)))
    }
}
