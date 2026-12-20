# odin-pdf

A read-only PDF library for Odin dev-2026-12. The first backend targets macOS
using CoreGraphics and PDFKit. No external runtime or application dependencies.

Add this repository as a submodule at `vendor/odin-pdf` and import it as
`import pdf "vendor/odin-pdf"` from your root package.

```odin
inspect :: proc(bytes: []u8) {
    doc, facts := pdf.open_bytes(bytes, {text = true, text_page_limit = 100_000})
    if facts.status != .Ok {return}
    defer pdf.close(&doc)
    if facts.page_count == 0 || facts.page_count > 100_000 {return}
    page := pdf.text(doc, 1, 4096)
    if page.status != .Ok {return}
    defer delete(page.units)
    // page.total_units is the full length before truncation.
}
```

Pages start at 1. Geometry returns raw crop and media boxes in PDF points
and the rotation angle. Opening copies the input. Keep exactly one owner.
Serialize access, close it after all borrowers finish, and free any returned
UTF-16 slice separately. A bounded prefix can split a surrogate pair.

Encrypted documents are rejected by default. The optional
`allow_unlocked_encrypted` only permits documents the OS already unlocked.
No password is attempted. Metadata-only opens skip PDFKit until
`enable_text`. The eager page limit controls automatic loading only.

The portable API lives in pdf.odin. Native handles and borrowed page
accessors belong to native_darwin.odin. Additional operating systems need
their own backend. Linux and Windows are currently unsupported.

Run `mise run test` on macOS to exercise both debug and optimized builds.
