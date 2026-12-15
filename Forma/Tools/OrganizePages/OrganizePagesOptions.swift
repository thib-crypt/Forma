import Foundation

struct OrganizePagesOptions: Codable, Equatable, Sendable {
    /// Blank = `<name> (modifié).pdf`.
    var outputName = ""
    /// The pages to write, in order. Empty = the document as it is (only used when the window passes no edit).
    var pages: [PDFPageSpec] = []
}
