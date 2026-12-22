import PDFKit
import PDFStudioKit
import UIKit

@MainActor
enum Samples {
    /// A two-page US-Letter document with real text, generated on the fly.
    static func pdfData(title: String) -> Data {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        return UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            let heading: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 22)]
            let sub: [NSAttributedString.Key: Any] = [.font: UIFont.boldSystemFont(ofSize: 14)]
            let body: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 11), .foregroundColor: UIColor.darkGray]
            let sections = [
                ("1. Introduction", "PDF Studio is a document viewer built from open-source parts and Apple's PDFKit. Select this text and choose Highlight from the menu, draw with the pen, add notes, stamps and a signature."),
                ("2. Viewing", "Pinch to zoom, scroll through pages, open thumbnails and search the whole document."),
                ("3. Annotating", "Every annotation can be selected, moved, recoloured, commented on and given a review status."),
                ("4. Sharing", "Share a PDF whose annotations stay editable in Acrobat and the web app, or a flattened copy. शुल्क विवरण — हिंदी पाठ भी।"),
            ]
            for p in 1...2 {
                ctx.beginPage()
                NSString(string: "\(title) — page \(p)").draw(at: CGPoint(x: 56, y: 50), withAttributes: heading)
                UIColor.systemBlue.setFill()
                UIRectFill(CGRect(x: 56, y: 84, width: 500, height: 2))
                var y: CGFloat = 104
                for (h, t) in sections {
                    NSString(string: h).draw(at: CGPoint(x: 56, y: y), withAttributes: sub)
                    y += 22
                    let r = NSString(string: t).boundingRect(with: CGSize(width: 500, height: 200), options: .usesLineFragmentOrigin, attributes: body, context: nil)
                    NSString(string: t).draw(with: CGRect(x: 56, y: y, width: 500, height: r.height), options: .usesLineFragmentOrigin, attributes: body, context: nil)
                    y += r.height + 18
                }
                UIColor.lightGray.setStroke()
                UIBezierPath(rect: CGRect(x: 56, y: 450, width: 500, height: 200)).stroke()
                NSString(string: "Answer area — draw here").draw(at: CGPoint(x: 220, y: 540), withAttributes: body)
            }
        }
    }

    /// Two versions of a rental agreement, to compare. The last page is a floor plan without text.
    static func agreement(changed: Bool) -> StudioDocument {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        let clauses = [
            "Residential tenancy agreement",
            "This agreement is made between the landlord and the tenant for the flat at 12 Garden Road. It starts on 1 \(changed ? "February" : "January") 2027 and runs for \(changed ? "twenty-four" : "twelve") months.",
            "The tenant pays a rent of \(changed ? "18,500" : "17,000") per month, on or before the fifth day of each month, by bank transfer.",
            changed ? "A late fee of 500 is charged for every week that the rent stays unpaid." : "",
            "The tenant pays a deposit equal to two months of rent. The landlord returns it within thirty days after the tenant leaves.",
            changed ? "Small pets are welcome if the tenant tells the landlord in writing." : "Pets are not allowed in the flat.",
            "The tenant keeps the flat clean and tells the landlord about damage without delay.",
            changed ? "" : "The tenant may not sublet any room.",
            "Either side may end this agreement with two months of notice in writing.",
        ].filter { !$0.isEmpty }
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in
            ctx.beginPage()
            var y: CGFloat = 60
            for c in clauses {
                let font: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13)]
                let h = NSString(string: c).boundingRect(with: CGSize(width: 475, height: 400), options: .usesLineFragmentOrigin, attributes: font, context: nil).height
                NSString(string: c).draw(with: CGRect(x: 60, y: y, width: 475, height: h), options: .usesLineFragmentOrigin, attributes: font, context: nil)
                y += h + 14
            }
            ctx.beginPage()
            let plan = UIBezierPath(rect: CGRect(x: 100, y: 200, width: 380, height: 260))
            plan.move(to: CGPoint(x: changed ? 330 : 280, y: 200))
            plan.addLine(to: CGPoint(x: changed ? 330 : 280, y: 460))
            if changed { plan.append(UIBezierPath(ovalIn: CGRect(x: 150, y: 300, width: 56, height: 56))) }
            plan.lineWidth = 3
            plan.stroke()
        }
        return StudioDocument(data: data, name: changed ? "Agreement, new.pdf" : "Agreement, old.pdf")!
    }

    static func editorDocument() -> StudioDocument {
        // a new document: PDFKit doesn't write an outline set on a loaded one
        let loaded = PDFDocument(data: pdfData(title: "Sample document"))!, pdf = PDFDocument()
        for i in 0..<loaded.pageCount { pdf.insert(loaded.page(at: i)!, at: i) }
        let root = PDFOutline()
        for p in 0..<pdf.pageCount {
            func entry(_ title: String, down y: CGFloat) -> PDFOutline {
                let o = PDFOutline(); o.label = title
                o.destination = PDFDestination(page: pdf.page(at: p)!, at: CGPoint(x: 0, y: 792 - y))
                return o
            }
            let page = entry("Page \(p + 1)", down: 0)
            page.insertChild(entry("Answer area", down: 440), at: 0)
            root.insertChild(page, at: p)
        }
        pdf.outlineRoot = root
        return StudioDocument(data: pdf.dataRepresentation()!, name: "sample.pdf")!
    }

    /// A page that is only a picture of text.
    @MainActor static func scan() -> StudioDocument {
        let page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let format = UIGraphicsImageRendererFormat(); format.scale = 2; format.opaque = true
        let picture = UIGraphicsImageRenderer(size: page.size, format: format).image { ctx in
            UIColor.white.setFill(); ctx.fill(page)
            for (i, line) in ["Student answer sheet", "Question 1: The answer is forty two.", "Question 2: Water boils at 100 degrees."].enumerated() {
                (line as NSString).draw(at: CGPoint(x: 60, y: 80 + i * 50), withAttributes: [.font: UIFont(name: "Helvetica", size: 22)!, .foregroundColor: UIColor.black])
            }
        }
        let data = UIGraphicsPDFRenderer(bounds: page).pdfData { ctx in ctx.beginPage(); picture.draw(in: page) }
        return StudioDocument(data: data, name: "Scan.pdf")!
    }

    /// Password-protected samples (copies of mobile/shared/encrypted).
    static func protected(_ name: String) -> StudioDocument {
        StudioDocument(url: Bundle.main.url(forResource: name, withExtension: "pdf")!)!
    }

    static func webAnnotationsDocument() -> StudioDocument {
        let doc = StudioDocument(data: pdfData(title: "Shared annotations"), name: "shared.pdf")!
        if let url = Bundle.main.url(forResource: "web-annotations", withExtension: "json"), let data = try? Data(contentsOf: url) {
            try? doc.importJSON(data)
        }
        return doc
    }

    /// Pages turned 0°, 90°, 180° and 270°, each with free text, a stamp and a distance measurement:
    /// everything must read upright as displayed.
    static func rotatedDocument() -> StudioDocument {
        let base = PDFDocument(data: pdfData(title: "Rotated pages"))!
        for i in 2..<4 { base.insert(base.page(at: i % 2)!.copy() as! PDFPage, at: i) }
        for i in 0..<4 { base.page(at: i)?.rotation = i * 90 }
        let doc = StudioDocument(data: base.dataRepresentation()!, name: "rotated.pdf")!
        for i in 0..<4 {
            doc.add(Annotation(page: i, kind: .freetext, color: "#e5484d", rect: Box(x: 60, y: 60, w: 260, h: 30),
                               text: "Page turned \(i * 90)° — upright text", fontSize: 14, author: "User 1"))
            doc.add(Annotation(page: i, kind: .stamp, color: "#1f6feb", strokeWidth: 2.5, rect: Box(x: 60, y: 110, w: 140, h: 34),
                               text: "APPROVED", author: "User 1"))
            doc.add(Annotation(page: i, kind: .distance, color: "#7c3aed", points: [Pt(x: 60, y: 190), Pt(x: 276, y: 190)],
                               measure: MeasureScale(factor: 1 / 72.0, unit: "in", precision: 2), author: "User 1"))
        }
        doc.selectedID = nil
        return doc
    }

    static func checkedCopy() -> StudioDocument {
        let doc = StudioDocument(data: pdfData(title: "Homework — checked copy"), name: "checked-copy.pdf")!
        if let url = Bundle.main.url(forResource: "reviewer-markup", withExtension: "xfdf"), let xml = try? String(contentsOf: url, encoding: .utf8) {
            _ = try? doc.mergeXFDF(xml)
        }
        return doc
    }
}
