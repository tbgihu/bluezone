import Foundation

/// A new issue on Bluezone's public repository, filled in with a fan check's report. The app only makes the link:
/// the browser opens it and the user submits it there, or not.
struct ReportLink {
    /// The link, with the report as a block of plain text.
    let url: URL
    /// Whether the link holds only the report's first lines.
    let cut: Bool

    private static let page = Paths.repository + "/issues/new"
    /// GitHub refuses addresses over about 8,000 characters. Signed out, it carries this one inside its sign-in
    /// page's, encoded again, so that is the length that counts.
    static let limit = 7500

    init(_ report: String) {
        let lines = report.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
        func url(_ text: String) -> String {
            "\(Self.page)?title=\(Self.encoded("Fan check failed"))&body=\(Self.encoded("```text\n\(text)\n```\n"))"
        }
        func fits(_ url: String) -> Bool { Self.encoded(url).count <= Self.limit }
        var link = url(lines.joined(separator: "\n"))
        cut = !fits(link)
        var kept = lines.count
        while !fits(link), kept > 0 {
            kept -= 1
            link = url((lines[..<kept] + ["(The report goes on.)"]).joined(separator: "\n"))
        }
        self.url = URL(string: link)!
    }

    /// Every byte but letters, digits and "-._~" as %XX, so "+", "&", "#" and line breaks arrive as they are.
    private static let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: plain)! }
}
