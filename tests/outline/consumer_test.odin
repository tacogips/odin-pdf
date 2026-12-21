#+build darwin
#+test
package outline_consumer

import "core:fmt"
import "core:strings"
import "core:testing"
import pdf "../.."

// Only the public API is used here. The fixture is built in memory with its own writer.
build :: proc(objects: []string) -> []u8 {
	b := strings.builder_make(context.temp_allocator)
	offsets := make([]int, len(objects), context.temp_allocator)
	strings.write_string(&b, "%PDF-1.7\n")
	for body, i in objects {
		offsets[i] = strings.builder_len(b)
		fmt.sbprintf(&b, "%d 0 obj\n%s\nendobj\n", i + 1, body)
	}
	xref := strings.builder_len(b)
	fmt.sbprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(objects) + 1)
	for o in offsets {
		fmt.sbprintf(&b, "%010d 00000 n \n", o)
	}
	fmt.sbprintf(&b, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(objects) + 1, xref)
	text := strings.to_string(b)
	out := make([]u8, len(text))
	copy(out, text)
	return out
}

@(test)
rows_survive_close_and_release_twice :: proc(t: ^testing.T) {
	bytes := build(
		[]string {
			"<< /Type /Catalog /Pages 2 0 R /Outlines 5 0 R >>",
			"<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
			"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>",
			"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>",
			"<< /Type /Outlines /First 6 0 R >>",
			"<< /Title (Intro) /Dest [3 0 R /Fit] /First 7 0 R /Next 8 0 R >>",
			"<< /Title <FEFF65E5672C> /Dest [4 0 R /Fit] >>",
			"<< /Title (Missing) /Dest /nowhere >>",
		},
	)
	defer delete(bytes)
	doc, facts := pdf.open_bytes(bytes)
	testing.expect_value(t, facts.status, pdf.Load_Status.Ok)
	if facts.status != .Ok {return}
	// The result must stay valid after the document is closed.
	result := pdf.outline(doc)
	pdf.close(&doc)
	testing.expect_value(t, result.status, pdf.Outline_Status.Ok)
	if !testing.expect_value(t, len(result.items), 3) {
		pdf.release_outline(&result)
		return
	}
	testing.expect_value(t, result.items[0].title, "Intro")
	testing.expect(t, result.items[0].depth == 0 && result.items[0].has_page && result.items[0].page == 1)
	testing.expect_value(t, result.items[1].title, "\xe6\x97\xa5\xe6\x9c\xac")
	testing.expect(t, result.items[1].depth == 1 && result.items[1].has_page && result.items[1].page == 2)
	testing.expect_value(t, result.items[2].title, "Missing")
	testing.expect(t, result.items[2].depth == 0 && !result.items[2].has_page && result.items[2].page == 0)
	// A closed document has no outline.
	after := pdf.outline(doc)
	testing.expect_value(t, after.status, pdf.Outline_Status.Invalid)
	pdf.release_outline(&after)
	// Releasing twice, and releasing a copy that was cleared, is harmless.
	pdf.release_outline(&result)
	pdf.release_outline(&result)
	testing.expect(t, result.items == nil && result.status == .Ok)
}

composite_pdf :: proc() -> []u8 {
	return build(
		[]string {
			"<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R /Names << /Dests 12 0 R >> >>",
			"<< /Type /Pages /Kids [3 0 R 4 0 R 5 0 R] /Count 3 >>",
			"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>",
			"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>",
			"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>",
			"<< /Type /Outlines /First 7 0 R >>",
			"<< /Title (Part One) /Dest [3 0 R /Fit] /First 9 0 R /Next 8 0 R >>",
			"<< /Title (Part Two) /Dest (second) /Next 10 0 R >>",
			"<< /Title <FEFF65E5672C> /Dest [4 0 R /Fit] >>",
			"<< /Title (Gone) /Dest /nowhere >>",
			"<< /Type /Filler >>",
			"<< /Names [(second) [5 0 R /Fit]] >>",
		},
	)
}

Want :: struct {
	title: string,
	depth: u16,
	page:  u32,
}

check_composite :: proc(t: ^testing.T, r: pdf.Outline_Result, loc := #caller_location) -> bool {
	want := [?]Want{{"Part One", 0, 1}, {"\xe6\x97\xa5\xe6\x9c\xac", 1, 2}, {"Part Two", 0, 3}, {"Gone", 0, 0}}
	if !testing.expect_value(t, r.status, pdf.Outline_Status.Ok, loc) {return false}
	if !testing.expect_value(t, len(r.items), len(want), loc) {return false}
	for w, i in want {
		it := r.items[i]
		testing.expectf(t, it.title == w.title && it.depth == w.depth && it.page == w.page && it.has_page == (w.page != 0), "row %d mismatch", i, loc = loc)
	}
	return true
}

@(test)
public_work_budget_binary_search_and_recovery :: proc(t: ^testing.T) {
	bytes := composite_pdf()
	defer delete(bytes)
	doc, facts := pdf.open_bytes(bytes)
	testing.expect_value(t, facts.status, pdf.Load_Status.Ok)
	if facts.status != .Ok {return}
	defer pdf.close(&doc)

	// Bounded binary search for the first successful budget in [0, 64,000,000].
	WORK_CEILING :: 64_000_000
	lo, hi := u64(0), u64(WORK_CEILING)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		r := pdf.outline(doc, work_budget = mid)
		#partial switch r.status {
		case .Ok:
			check_composite(t, r)
			hi = mid
		case .Work_Limit:
			testing.expect(t, r.items == nil)
			lo = mid + 1
		case:
			testing.expectf(t, false, "unexpected status %v at budget %d", r.status, mid)
			pdf.release_outline(&r)
			return
		}
		pdf.release_outline(&r)
	}
	cost := lo
	testing.expectf(t, cost > 3 && cost < WORK_CEILING, "implausible cost %d", cost)

	// Adjacent calls, interleaved with defaults and extreme budgets on one live document.
	retained := pdf.outline(doc, work_budget = cost)
	check_composite(t, retained)
	for budget in ([?]u64{cost - 1, 0, 1, cost, WORK_CEILING, WORK_CEILING + 1, 1 << 32 + 1, max(u64), cost - 1}) {
		r := pdf.outline(doc, work_budget = budget)
		if budget >= cost {
			check_composite(t, r)
		} else {
			testing.expectf(t, r.status == .Work_Limit && r.items == nil, "budget %d: %v", budget, r.status)
		}
		pdf.release_outline(&r)
		d := pdf.outline(doc)
		check_composite(t, d)
		pdf.release_outline(&d)
	}
	pdf.close(&doc)
	check_composite(t, retained)
	pdf.release_outline(&retained)
	closed := pdf.outline(doc, work_budget = 0)
	testing.expect_value(t, closed.status, pdf.Outline_Status.Invalid)
	pdf.release_outline(&closed)
}

@(test)
zero_and_empty_consumer_inputs :: proc(t: ^testing.T) {
	r := pdf.outline(pdf.Document{})
	testing.expect_value(t, r.status, pdf.Outline_Status.Invalid)
	pdf.release_outline(&r)
	pdf.release_outline(nil)
	bad := []u8{1, 2, 3}
	doc, facts := pdf.open_bytes(bad)
	testing.expect_value(t, facts.status, pdf.Load_Status.Invalid)
	r2 := pdf.outline(doc)
	testing.expect_value(t, r2.status, pdf.Outline_Status.Invalid)
	pdf.release_outline(&r2)
}
