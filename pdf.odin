// Read-only, one-based PDF operations. Document copies are borrows.
package pdf

import "core:mem"
import policy "outline_policy"

// One outline row. `title` is owned UTF-8 and never empty. `depth` is zero at the top level.
// `has_page` is true exactly when the destination resolved to a page of this document;
// `page` is then in 1 through Doc_Facts.page_count and is zero otherwise.
Outline_Item :: policy.Item

// Ok publishes rows (possibly none). Every other status publishes no rows.
//   Invalid      zero or closed Document
//   No_Memory    the allocator refused a request
//   Entry_Limit  more than 20,000 eligible rows
//   Byte_Limit   more than 16 MiB of UTF-8 title bytes
//   Work_Limit   the work budget of one call (64 million units unless lowered) was exhausted
//   Overflow     a page count or allocation size is not representable
Outline_Status :: policy.Status

// The caller owns the result and releases it once with release_outline using the same
// allocator, which stays live until then. Copies borrow and must not be released.
Outline_Result :: struct {
	status:    Outline_Status,
	items:     []Outline_Item,
	allocator: mem.Allocator,
}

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

// Read-only outline in stable depth-first order. Borrows a live Document under the same
// serialization rule as text and geometry; nothing is reopened and no action is executed.
// Titles and rows are owned by `a` (all scratch uses it too) and survive close. An empty
// outline is Ok with no rows. Bookmark fallbacks and zero-based conversion are the caller's.
//
// `work_budget` is the per-call work allowance in the walker's accounting units (one counter
// covers catalog access, indexing, traversal and resolution). It defaults to, and is clamped
// to, 64,000,000: a larger request (up to the maximum u64) behaves exactly like the default,
// so it can lower but never raise the limit. Rows (20,000), aggregate UTF-8 title bytes
// (16 MiB) and depths (15 item, 63 name tree) never change. Zero permits no positive debit:
// any walk that must read the catalog fails with Work_Limit and no rows, while a closed
// document is still Invalid. A budget equal to the measured cost succeeds; one unit less
// returns Work_Limit with no rows. The budget is not retained between calls.
outline :: proc(doc: Document, a: mem.Allocator = context.allocator, work_budget: u64 = policy.MAX_WORK) -> Outline_Result {
	result, _ := backend_outline(doc, outline_limits(work_budget), a)
	return result
}

// Value copy of the default limits whose work is the unsigned minimum of the request and the
// default ceiling. Nothing else is restricted and nothing is shared.
@(private)
outline_limits :: proc "contextless" (work_budget: u64) -> policy.Limits {
	limits := policy.DEFAULT_LIMITS
	limits.work = min(work_budget, limits.work)
	return limits
}

// Frees every title and the row slice with their original sizes and allocator, then clears
// the result. Tolerates nil, a zero result and repeated calls.
release_outline :: proc(result: ^Outline_Result) {
	if result == nil {
		return
	}
	if result.items != nil {
		for item in result.items {
			delete(item.title, result.allocator)
		}
		delete(result.items, result.allocator)
	}
	result^ = {}
}
