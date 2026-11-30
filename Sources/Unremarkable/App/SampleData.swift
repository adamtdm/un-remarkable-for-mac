import AppKit
import PDFKit
import RMKit

/// A separate local library selected at launch, before any stores open.
enum SampleData {
    static let argument = "--sample-data"
    static let isActive = CommandLine.arguments.contains(argument)

    @MainActor
    static func switchLibrary() async throws {
        let arguments = isActive ? [] : [argument]
        if Bundle.main.bundleURL.pathExtension == "app" {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            configuration.arguments = arguments
            _ = try await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        } else {
            let process = Process()
            process.executableURL = Bundle.main.executableURL
            process.arguments = arguments
            try process.run()
        }
        NSApp.terminate(nil)
    }

    static func populate(db: LibraryDatabase, blobs: BlobStore, meetings: MeetingStore) throws {
        let seedKey = "sampleDataSeeded"
        guard db.value(seedKey) == nil else { return }

        let now = Date.now
        let project = DocumentItem(id: "sample-project", name: "Studio project", kind: .folder)
        let reading = DocumentItem(id: "sample-reading", name: "Reading shelf", kind: .folder)
        let fieldwork = DocumentItem(id: "sample-fieldwork", name: "Fieldwork", parent: project.id, kind: .folder)
        let planning = try notebook(id: "sample-planning", name: "Studio planning", parent: project.id,
                                    tags: ["work", "planning"], markdown: """
            # Studio planning
            The launch budget is £2,400. Reserve £600 for printing and £300 for the venue.
            - [ ] Send the revised budget to Maya
            - [x] Book the studio for Friday

            ---

            ## Friday checklist
            Bring the proof copies, feedback cards and the sign-in sheet.
            """, db: db, blobs: blobs, pinned: true)
        let journal = try notebook(id: "sample-journal", name: "Field journal", parent: fieldwork.id,
                                   tags: ["research"], markdown: "# Field journal\nPrinted prototypes drew the most feedback.", db: db, blobs: blobs)
        let draft = try notebook(id: "sample-draft", name: "Old launch draft", parent: "trash",
                                 tags: [], markdown: "# Old launch draft\nAn earlier plan for the studio.", db: db, blobs: blobs)

        var review = Meeting(id: "sample-review", title: "Studio launch review", startedAt: now.addingTimeInterval(-86_400))
        review.duration = 1_560
        review.attendees = ["Maya Chen", "Sam Reid"]
        review.linkedDocumentID = planning.id
        review.myNotes = "Friday works for the studio walk-through. Bring two printed proofs."
        review.aiNotes = """
        ## Decisions
        Keep the launch budget at £2,400 and use the studio for Friday’s walk-through.
        ## Action items
        - [ ] Share the print proofs with Sam
        """
        review.transcript = [
            TranscriptSegment(speaker: .me, start: 8, end: 13, text: "Can we keep the launch budget at £2,400?"),
            TranscriptSegment(speaker: .them, start: 14, end: 21, text: "Yes. I can review the print proofs before Friday."),
        ]
        var kickoff = Meeting(id: "sample-kickoff", title: "Project kickoff", startedAt: now.addingTimeInterval(-4 * 86_400))
        kickoff.duration = 1_200
        kickoff.myNotes = "Start with three prototypes and collect visitor feedback."
        let pdf = try briefing(review, parent: reading.id, blobs: blobs, now: now)
        let book = try book(parent: reading.id, blobs: blobs, now: now)
        try meetings.save(review)
        try meetings.save(kickoff)

        db.upsert([project, reading, fieldwork, planning, journal, draft, pdf, book])
        db.setBody(review.aiNotes + "\n" + review.myNotes, for: pdf)
        db.setBody("Small habits grow when we tie them to something we already do.", for: book)
        db.mergeTasks([
            TaskItem(text: "Send the revised budget to Maya", source: .typed, docID: planning.id, docName: planning.name),
            TaskItem(text: "Book the studio for Friday", source: .typed, docID: planning.id, docName: planning.name, done: true),
            TaskItem(text: "Share the print proofs with Sam", source: .meeting, docID: review.id, docName: review.title),
            TaskItem(text: "Pack the feedback cards", source: .captured),
        ])
        db.setValue("1", for: seedKey)
    }

    private static func notebook(id: String, name: String, parent: String, tags: [String], markdown: String,
                                 db: LibraryDatabase, blobs: BlobStore, pinned: Bool = false) throws -> DocumentItem {
        let content = TypedNotebook.pages(fromMarkdown: markdown)
        var pages: [PageRef] = []
        var files: [String: String] = [:]
        for (index, paragraphs) in content.enumerated() {
            let page = PageRef(pageID: "page-\(index + 1)")
            pages.append(page)
            files["\(id)/\(page.pageID).rm"] = try store(RmWriter.page(paragraphs: paragraphs), in: blobs)
        }
        let doc = DocumentItem(id: id, name: name, parent: parent, kind: .notebook, pageCount: pages.count,
                               pinned: pinned, tags: tags, hash: sha256Hex(Data(files.values.sorted().joined().utf8)),
                               subfiles: files, pages: pages)
        db.setBody(markdown, for: doc)
        return doc
    }

    private static func briefing(_ meeting: Meeting, parent: String, blobs: BlobStore, now: Date) throws -> DocumentItem {
        let id = "sample-briefing"
        let rendered = MeetingPDF.render(meeting)
        guard let pdf = PDFDocument(data: rendered), let first = pdf.page(at: 0) else {
            throw RMError.malformed("Could not create the sample PDF.")
        }
        if let selection = pdf.findString("Keep the launch budget at £2,400", withOptions: []).first {
            let highlight = PDFAnnotation(bounds: selection.bounds(for: first), forType: .highlight, withProperties: nil)
            highlight.color = .systemYellow.withAlphaComponent(0.45)
            highlight.contents = selection.string
            first.addAnnotation(highlight)
        }
        let hash = try store(pdf.dataRepresentation() ?? rendered, in: blobs)
        return DocumentItem(id: id, name: "Launch briefing", parent: parent, kind: .pdf, pageCount: pdf.pageCount,
                            pinned: true, lastOpened: now, lastOpenedPage: 1, tags: ["work"], hash: hash,
                            subfiles: ["\(id).pdf": hash])
    }

    private static func book(parent: String, blobs: BlobStore, now: Date) throws -> DocumentItem {
        let id = "sample-habits"
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let contents = folder.appending(path: "contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "META-INF"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = [
            "mimetype": "application/epub+zip",
            "META-INF/container.xml": """
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
            <rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
            """,
            "book.opf": """
            <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
            <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="book-id">sample-habits</dc:identifier>
            <dc:title>Small habits</dc:title><dc:language>en</dc:language><meta property="dcterms:modified">2026-01-01T00:00:00Z</meta></metadata>
            <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="one" href="one.xhtml" media-type="application/xhtml+xml"/>
            <item id="two" href="two.xhtml" media-type="application/xhtml+xml"/></manifest>
            <spine><itemref idref="one"/><itemref idref="two"/></spine></package>
            """,
            "nav.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Contents</title></head>
            <body><nav epub:type="toc"><ol><li><a href="one.xhtml">Start small</a></li><li><a href="two.xhtml">Keep going</a></li></ol></nav></body></html>
            """,
            "one.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Start small</title></head>
            <body><h1>Start small</h1><p>Small habits grow when we tie them to something we already do.</p></body></html>
            """,
            "two.xhtml": """
            <html xmlns="http://www.w3.org/1999/xhtml"><head><title>Keep going</title></head>
            <body><h1>Keep going</h1><p>Notice what worked, adjust what did not, and try again tomorrow.</p></body></html>
            """,
        ]
        for (path, text) in files {
            try Data(text.utf8).write(to: contents.appending(path: path))
        }
        let archive = folder.appending(path: "book.epub")
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = contents
        zip.arguments = ["-q", "-0", archive.path, "mimetype"] + files.keys.filter { $0 != "mimetype" }.sorted()
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw RMError.malformed("Could not create the sample EPUB.") }
        let hash = try store(Data(contentsOf: archive), in: blobs)
        return DocumentItem(id: id, name: "Small habits", parent: parent, kind: .epub, pageCount: 2,
                            lastOpened: now.addingTimeInterval(-3600), tags: ["reading"], hash: hash,
                            subfiles: ["\(id).epub": hash])
    }

    private static func store(_ data: Data, in blobs: BlobStore) throws -> String {
        let hash = sha256Hex(data)
        try blobs.put(hash, data: data)
        return hash
    }
}
