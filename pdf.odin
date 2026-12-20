// Read-only, one-based PDF operations. Document copies are borrows.
package pdf

import "core:mem"

Options :: struct {
    allow_unlocked_encrypted: bool,
    text: bool,
    // Above this limit return metadata only. Zero means no limit.
    text_page_limit: u64,
}

Load_Status :: enum u8 {
	Ok,
	Invalid,
	Encrypted,
	No_Memory,
}

Text_Status :: enum u8 {
	Ok,
	Missing,
	No_Memory,
}

Doc_Facts :: struct {
	status:     Load_Status,
	page_count: u64,
	major:      i32,
	minor:      i32,
}

Rect :: struct {
	x, y, w, h: f64,
}

Page_Units :: struct {
	status:      Text_Status,
	units:       []u16, // owned by `a`
	total_units: u64,
}

open_bytes :: proc(bytes: []u8, options := Options{}) -> (Document, Doc_Facts) {
	return backend_open(bytes, options)
}

close :: proc(doc: ^Document) {
	backend_close(doc)
}

geometry :: proc(doc: Document, page: u32) -> (crop, media: Rect, angle: i32, ok: bool) {
	return backend_geometry(doc, page)
}

// Enable text lazily. Serialize this call against all other users of the handle.
enable_text :: proc(doc: ^Document) -> bool {
	return backend_enable_text(doc)
}

// The caller frees result.units with a. A bounded prefix may end within a surrogate pair.
text :: proc(doc: Document, page: u32, max_units: u64, a: mem.Allocator = context.allocator) -> Page_Units {
	return backend_text(doc, page, max_units, a)
}
