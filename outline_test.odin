#+build darwin
package pdf

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import policy "outline_policy"

// ---------------------------------------------------------------------------------------
// Fixture builders. Page objects are 3, 4 and 5 (one-based pages 1, 2 and 3); the outline
// root is object 6 and items start at object 7.

make_pdf :: proc(objects: []string, a: mem.Allocator = context.allocator) -> []u8 {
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
	out := make([]u8, len(text), a)
	copy(out, text)
	return out
}

outline_pdf :: proc(items, extras: []string, catalog_extra := "", pages := 3) -> []u8 {
	objects := make([dynamic]string, 0, 16 + len(items) + len(extras), context.temp_allocator)
	kids := "3 0 R 4 0 R 5 0 R"
	switch pages {
	case 0:
		kids = ""
	case 1:
		kids = "3 0 R"
	}
	append(&objects, fmt.aprintf("<< /Type /Catalog /Pages 2 0 R /Outlines 6 0 R %s >>", catalog_extra, allocator = context.temp_allocator))
	append(&objects, fmt.aprintf("<< /Type /Pages /Kids [%s] /Count %d >>", kids, pages, allocator = context.temp_allocator))
	for _ in 0 ..< 3 {
		append(&objects, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] >>")
	}
	if len(items) > 0 {
		append(&objects, "<< /Type /Outlines /First 7 0 R >>")
	} else {
		append(&objects, "<< /Type /Outlines >>")
	}
	append(&objects, ..items)
	append(&objects, ..extras)
	return make_pdf(objects[:])
}

hex_string :: proc(raw: []u8) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_byte(&b, '<')
	for x in raw {
		fmt.sbprintf(&b, "%02X", x)
	}
	strings.write_byte(&b, '>')
	return strings.to_string(b)
}

item_text :: proc(format: string, args: ..any) -> string {
	return fmt.aprintf(format, ..args, allocator = context.temp_allocator)
}

// `count` siblings with the same title, linked by /Next. Item k is object 7 + k.
chain_items :: proc(count: int, title: string) -> []string {
	items := make([]string, count, context.temp_allocator)
	for k in 0 ..< count {
		if k + 1 < count {
			items[k] = item_text("<< /Title %s /Next %d 0 R >>", title, 8 + k)
		} else {
			items[k] = item_text("<< /Title %s >>", title)
		}
	}
	return items
}

Row :: struct {
	title: string,
	depth: u16,
	page:  u32, // zero is unresolved
}

expect_rows :: proc(t: ^testing.T, r: Outline_Result, rows: []Row, loc := #caller_location) {
	testing.expect_value(t, r.status, Outline_Status.Ok, loc)
	if !testing.expect_value(t, len(r.items), len(rows), loc) {
		return
	}
	for row, i in rows {
		item := r.items[i]
		testing.expectf(t, item.title == row.title, "row %d: title %q, expected %q", i, item.title, row.title, loc = loc)
		testing.expectf(t, item.depth == row.depth, "row %d (%s): depth %d, expected %d", i, row.title, item.depth, row.depth, loc = loc)
		testing.expectf(t, item.has_page == (row.page != 0), "row %d (%s): has_page %v", i, row.title, item.has_page, loc = loc)
		testing.expectf(t, item.page == row.page, "row %d (%s): page %d, expected %d", i, row.title, item.page, row.page, loc = loc)
	}
}

open_fixture :: proc(t: ^testing.T, bytes: []u8) -> (doc: Document, ok: bool) {
	facts: Doc_Facts
	doc, facts = open_bytes(bytes)
	ok = facts.status == .Ok
	testing.expect_value(t, facts.status, Load_Status.Ok)
	return
}

// ---------------------------------------------------------------------------------------
// Allocator that counts requests, refuses the Nth, and checks every free against the
// original allocation size.

Counting :: struct {
	backing:  runtime.Allocator,
	fail_at:  int,
	count:    int,
	bad_free: int,
	sizes:    map[rawptr]int,
}

counting_make :: proc(c: ^Counting, fail_at: int) -> runtime.Allocator {
	c.backing = runtime.heap_allocator()
	c.fail_at = fail_at
	c.count = 0
	c.bad_free = 0
	c.sizes = make(map[rawptr]int, runtime.heap_allocator())
	return runtime.Allocator{procedure = counting_proc, data = c}
}

counting_destroy :: proc(c: ^Counting) {
	delete(c.sizes)
}

counting_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	c := cast(^Counting)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		c.count += 1
		if c.fail_at != 0 && c.count == c.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && len(out) > 0 {
			c.sizes[raw_data(out)] = size
		}
		return out, err
	case .Resize, .Resize_Non_Zeroed:
		c.count += 1
		if c.fail_at != 0 && c.count == c.fail_at {
			return nil, .Out_Of_Memory
		}
		if old_memory != nil {
			recorded, known := c.sizes[old_memory]
			if !known || recorded != old_size {
				c.bad_free += 1
			}
		}
		out, err := c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			if old_memory != nil {
				delete_key(&c.sizes, old_memory)
			}
			if len(out) > 0 {
				c.sizes[raw_data(out)] = size
			}
		}
		return out, err
	case .Free:
		if old_memory != nil {
			recorded, known := c.sizes[old_memory]
			if !known || recorded != old_size {
				c.bad_free += 1
			}
			delete_key(&c.sizes, old_memory)
		}
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------------------
// Traversal

cycle_fixture :: proc() -> []u8 {
	items := []string {
		"<< /Title (Intro) /Parent 6 0 R /First 8 0 R /Next 9 0 R /Dest [3 0 R /Fit] >>",
		"<< /Title (Sub) /Parent 7 0 R /Dest [4 0 R /XYZ 0 0 0] /Next 7 0 R >>", // cycle back to Intro
		"<< /Title (Chapter Two) /Parent 6 0 R /Dest [4 0 R /Fit] /Next 8 0 R >>", // repeats Sub
	}
	return outline_pdf(items, nil)
}

@(test)
outline_cycle_resumes_outer_siblings :: proc(t: ^testing.T) {
	bytes := cycle_fixture()
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)
	r := outline(doc)
	defer release_outline(&r)
	expect_rows(t, r, []Row{{"Intro", 0, 1}, {"Sub", 1, 2}, {"Chapter Two", 0, 2}})
}

@(test)
outline_shared_children_and_blank_parents :: proc(t: ^testing.T) {
	items := []string {
		"<< /Title (   ) /First 9 0 R /Next 8 0 R >>", // blank parent still has children and a sibling
		"<< /Next 10 0 R /First 9 0 R >>", // untitled; its child repeats
		"<< /Title (Shared) /Dest [5 0 R] >>",
		"<< /Title (Tail) /Dest [3 0 R] >>",
	}
	bytes := outline_pdf(items, nil)
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)
	r := outline(doc)
	defer release_outline(&r)
	// Item 7 (blank) -> child Shared at depth 1; sibling 8 (untitled) -> shared child already
	// visited; its sibling Tail resumes at depth zero.
	expect_rows(t, r, []Row{{"Shared", 1, 3}, {"Tail", 0, 1}})
}

@(test)
outline_destination_forms :: proc(t: ^testing.T) {
	items := []string {
		"<< /Title (Direct) /Dest [3 0 R /Fit] /Next 8 0 R >>",
		"<< /Title (GoTo) /A << /S /GoTo /D [4 0 R /Fit] >> /Next 9 0 R >>",
		"<< /Title (Named) /Dest /nm /Next 10 0 R >>",
		"<< /Title (StrKey) /Dest (str) /Next 11 0 R >>",
		"<< /Title (Remote) /A << /S /GoToR /D [3 0 R] /F (x.pdf) >> /Next 12 0 R >>",
		"<< /Title (Uri) /A << /S /URI /URI (http://example.invalid/) >> /Next 13 0 R >>",
		"<< /Title (MissingMasks) /Dest /nope /A << /S /GoTo /D [3 0 R] >> /Next 14 0 R >>",
		"<< /Title (BadFirst) /Dest [0 3 0 R /Fit] /Next 15 0 R >>",
		"<< /Title (Foreign) /Dest [<< /Type /Page /X 1 >> /Fit] /Next 16 0 R >>",
		"<< /Title (Indirect) /Dest 21 0 R /Next 17 0 R >>",
		"<< /Title (NoTarget) /Next 18 0 R >>",
		"<< /Title (Launch) /A << /S /Launch /D [3 0 R] >> /Next 19 0 R >>",
		"<< /Title (NumDest) /Dest 5 /A << /S /GoTo /D [4 0 R] >> /Next 20 0 R >>",
		"<< /Title (Legacy) /Dest /lg >>",
	}
	extras := []string {
		"[4 0 R /Fit]", // 21
		"<< /nm [5 0 R /Fit] /lg [3 0 R] >>", // 22
		"<< /Names [(str) << /D [4 0 R /Fit] >> (wrap) 21 0 R] >>", // 23
	}
	bytes := outline_pdf(items, extras, "/Dests 22 0 R /Names << /Dests 23 0 R >>")
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)
	r := outline(doc)
	defer release_outline(&r)
	expect_rows(
		t,
		r,
		[]Row {
			{"Direct", 0, 1},
			{"GoTo", 0, 2},
			{"Named", 0, 3},
			{"StrKey", 0, 2},
			{"Remote", 0, 0},
			{"Uri", 0, 0},
			{"MissingMasks", 0, 0},
			{"BadFirst", 0, 0},
			{"Foreign", 0, 0},
			{"Indirect", 0, 2},
			{"NoTarget", 0, 0},
			{"Launch", 0, 0},
			{"NumDest", 0, 2},
			{"Legacy", 0, 1},
		},
	)
	for item in r.items {
		testing.expect(t, item.has_page == (item.page >= 1 && item.page <= 3))
	}
}

@(test)
outline_named_destination_trees :: proc(t: ^testing.T) {
	items := []string {
		"<< /Title (a) /Dest (a) /Next 8 0 R >>",
		"<< /Title (a-nul-b) /Dest <610062> /Next 9 0 R >>",
		"<< /Title (dup) /Dest (dup) /Next 10 0 R >>",
		"<< /Title (dup2) /Dest (dup2) /Next 11 0 R >>",
		"<< /Title (odd) /Dest (odd) /Next 12 0 R >>",
		"<< /Title (tail) /Dest (tail) /Next 13 0 R >>",
		"<< /Title (lg) /Dest /lg /Next 14 0 R >>",
		"<< /Title (prefix) /Dest <6100> /Next 15 0 R >>",
		"<< /Title (kid) /Dest (kid) /Next 16 0 R >>",
		"<< /Title (cyc) /Dest (cyc) >>",
	}
	extras := []string {
		// 17: root with local pairs before Kids; the kid list names the root again.
		"<< /Names [(a) [3 0 R] <610062> [4 0 R] (dup) [3 0 R] (dup) [null] (dup2) [3 0 R] (dup2) [5 0 R] (lg) [5 0 R] (odd) [4 0 R] (tail)] /Kids [18 0 R 17 0 R] >>",
		// 18: second-level node whose Kids point back at the root.
		"<< /Names [(kid) [4 0 R /Fit] (cyc) [3 0 R]] /Kids [17 0 R] >>",
		// 19: legacy dictionary; the tree is loaded later and wins.
		"<< /lg [3 0 R] >>",
	}
	bytes := outline_pdf(items, extras, "/Dests 19 0 R /Names << /Dests 17 0 R >>")
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)
	r := outline(doc)
	defer release_outline(&r)
	expect_rows(
		t,
		r,
		[]Row {
			{"a", 0, 1},
			{"a-nul-b", 0, 2},
			{"dup", 0, 1}, // a later invalid binding does not replace a resolved one
			{"dup2", 0, 3}, // the last resolved binding wins
			{"odd", 0, 2},
			{"tail", 0, 0}, // the odd tail has no value
			{"lg", 0, 3},
			{"prefix", 0, 0}, // "a" followed by NUL is not "a"
			{"kid", 0, 2},
			{"cyc", 0, 1},
		},
	)
}

@(test)
outline_title_encodings :: proc(t: ^testing.T) {
	titles := [][]u8 {
		{0xfe, 0xff, 0x65, 0xe5, 0x67, 0x2c}, // CJK
		{0xfe, 0xff, 0xd8, 0x3d, 0xde, 0x00}, // four-byte pair
		{0xfe, 0xff, 0xd8, 0x00, 0x00, 0x41}, // isolated surrogate
		{0xfe, 0xff, 0x00, 0x41, 0x42}, // odd tail
		{0xef, 0xbb, 0xbf, 'A', 0xff, 'B'}, // invalid after the UTF-8 mark
		{'A', 0xe9}, // invalid unmarked: every byte is its scalar
		{0xc2, 0xa0, 'x', ' ', 0xc2, 0xa0}, // trim
		{'A', 0, 'B'}, // embedded NUL
		{' ', ' '}, // whitespace only is omitted
		{0xfe, 0xff}, // mark only is omitted
	}
	items := make([]string, len(titles), context.temp_allocator)
	for raw, k in titles {
		if k + 1 < len(titles) {
			items[k] = item_text("<< /Title %s /Next %d 0 R >>", hex_string(raw), 8 + k)
		} else {
			items[k] = item_text("<< /Title %s >>", hex_string(raw))
		}
	}
	bytes := outline_pdf(items, nil)
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)
	r := outline(doc)
	defer release_outline(&r)
	expect_rows(
		t,
		r,
		[]Row {
			{"\xe6\x97\xa5\xe6\x9c\xac", 0, 0},
			{"\xf0\x9f\x98\x80", 0, 0},
			{"\xef\xbf\xbdA", 0, 0},
			{"A", 0, 0},
			{"A\xef\xbf\xbdB", 0, 0},
			{"A\xc3\xa9", 0, 0},
			{"x", 0, 0},
			{"A\x00B", 0, 0},
		},
	)
	if len(r.items) == 8 {
		testing.expect_value(t, len(r.items[7].title), 3)
		testing.expect_value(t, len(r.items[1].title), 4)
	}
}

// A nest of `levels` first-children and, below the item at depth 15, a titled sibling.
@(test)
outline_item_depth_window :: proc(t: ^testing.T) {
	for levels in 15 ..= 18 {
		items := make([]string, levels + 1, context.temp_allocator)
		for k in 0 ..< levels {
			parts := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&parts, "<< /Title (d%d)", k)
			if k + 1 < levels {
				fmt.sbprintf(&parts, " /First %d 0 R", 8 + k)
			}
			if k == 15 {
				fmt.sbprintf(&parts, " /Next %d 0 R", 7 + levels)
			}
			strings.write_string(&parts, " >>")
			items[k] = strings.to_string(parts)
		}
		items[levels] = "<< /Title (after) >>"
		bytes := outline_pdf(items, nil)
		doc, ok := open_fixture(t, bytes)
		delete(bytes)
		if !ok {continue}
		r := outline(doc)
		rows := make([dynamic]Row, 0, 20, context.temp_allocator)
		for k in 0 ..< min(levels, 16) {
			append(&rows, Row{item_text("d%d", k), u16(k), 0})
		}
		if levels >= 16 {
			append(&rows, Row{"after", 15, 0})
		} else {
			// With fewer levels the item 'after' is nobody's sibling and is unreachable.
		}
		expect_rows(t, r, rows[:])
		release_outline(&r)
		close(&doc)
	}
}

@(test)
outline_name_tree_depth_window :: proc(t: ^testing.T) {
	for leaf_depth in 62 ..= 65 {
		extras := make([]string, leaf_depth + 1, context.temp_allocator)
		for k in 0 ..< leaf_depth {
			extras[k] = item_text("<< /Kids [%d 0 R] >>", 9 + k)
		}
		extras[leaf_depth] = "<< /Names [(deep) [4 0 R]] >>"
		// Object 7 is the item, node k is object 8 + k.
		items := []string{"<< /Title (deep) /Dest (deep) >>"}
		bytes := outline_pdf(items, extras, "/Names << /Dests 8 0 R >>")
		doc, ok := open_fixture(t, bytes)
		delete(bytes)
		if !ok {continue}
		r := outline(doc)
		expected := u32(2) if leaf_depth <= 63 else 0
		expect_rows(t, r, []Row{{"deep", 0, expected}})
		release_outline(&r)
		close(&doc)
	}
}

// ---------------------------------------------------------------------------------------
// Caps

@(test)
outline_default_entry_cap :: proc(t: ^testing.T) {
	for count in ([?]int{19_999, 20_000, 20_001}) {
		bytes := outline_pdf(chain_items(count, "(t)"), nil)
		doc, ok := open_fixture(t, bytes)
		delete(bytes)
		if !ok {continue}
		r := outline(doc)
		if count <= 20_000 {
			testing.expect_value(t, r.status, Outline_Status.Ok)
			testing.expect_value(t, len(r.items), count)
		} else {
			testing.expect_value(t, r.status, Outline_Status.Entry_Limit)
			testing.expect(t, r.items == nil)
		}
		release_outline(&r)
		close(&doc)
	}
}

@(test)
outline_private_caps :: proc(t: ^testing.T) {
	bytes := outline_pdf(chain_items(5, "(t)"), nil)
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)
	lim := policy.DEFAULT_LIMITS
	for rows in 3 ..= 6 {
		lim.rows = rows
		r, _ := backend_outline(doc, lim, context.allocator)
		if rows >= 5 {
			testing.expect_value(t, r.status, Outline_Status.Ok)
			testing.expect_value(t, len(r.items), 5)
		} else {
			testing.expect_value(t, r.status, Outline_Status.Entry_Limit)
			testing.expect(t, r.items == nil)
		}
		release_outline(&r)
	}
}

@(test)
outline_byte_cap_counts_expanded_utf8 :: proc(t: ^testing.T) {
	// Three one-byte Latin-1 titles expand to 2 bytes each; two UTF-16 CJK titles of four raw
	// bytes encode to 3 each. Both series total six UTF-8 bytes.
	series := [2][]string {
		{"<E9>", "<E9>", "<E9>"},
		{"<FEFF65E5>", "<FEFF672C>"},
	}
	for titles in series {
		items := make([]string, len(titles), context.temp_allocator)
		for raw, k in titles {
			if k + 1 < len(titles) {
				items[k] = item_text("<< /Title %s /Next %d 0 R >>", raw, 8 + k)
			} else {
				items[k] = item_text("<< /Title %s >>", raw)
			}
		}
		bytes := outline_pdf(items, nil)
		doc, ok := open_fixture(t, bytes)
		delete(bytes)
		if !ok {continue}
		lim := policy.DEFAULT_LIMITS
		for budget in u64(5) ..= 7 {
			lim.title_bytes = budget
			r, _ := backend_outline(doc, lim, context.allocator)
			if budget >= 6 {
				testing.expect_value(t, r.status, Outline_Status.Ok)
				testing.expect_value(t, len(r.items), len(titles))
			} else {
				testing.expect_value(t, r.status, Outline_Status.Byte_Limit)
				testing.expect(t, r.items == nil)
			}
			release_outline(&r)
		}
		close(&doc)
	}
}

@(test)
outline_work_limit_is_exact :: proc(t: ^testing.T) {
	// Normal, name-heavy and untitled looping fixtures. The measured work must pass exactly
	// and every smaller budget must fail with no rows.
	loops := []string {
		"<< /Next 8 0 R /First 9 0 R >>",
		"<< /Next 7 0 R /First 7 0 R >>",
		"<< /First 8 0 R /Next 8 0 R >>",
	}
	fixtures := [3][]u8{cycle_fixture(), outline_pdf(loops, nil), {}}
	items := []string {
		"<< /Title (a) /Dest (a) /Next 8 0 R >>",
		"<< /Title (b) /Dest /b >>",
	}
	extras := []string{"<< /Names [(a) [3 0 R] (z) [null]] /Kids [10 0 R 9 0 R] >>", "<< /Names [(b) [4 0 R]] /Kids [9 0 R 8 0 R] >>"}
	fixtures[2] = outline_pdf(items, extras, "/Dests << /b [5 0 R] >> /Names << /Dests 9 0 R >>")
	defer {
		for f in fixtures {
			delete(f)
		}
	}
	for bytes, f in fixtures {
		doc, ok := open_fixture(t, bytes)
		if !ok {continue}
		defer close(&doc)
		base, used := backend_outline(doc, policy.DEFAULT_LIMITS, context.allocator)
		testing.expect_value(t, base.status, Outline_Status.Ok)
		testing.expectf(t, used > 3, "fixture %d: implausible work %d", f, used)
		lim := policy.DEFAULT_LIMITS
		lim.work = used
		again, used2 := backend_outline(doc, lim, context.allocator)
		testing.expect_value(t, again.status, Outline_Status.Ok)
		testing.expect_value(t, used2, used)
		testing.expect_value(t, len(again.items), len(base.items))
		release_outline(&again)
		for budget in u64(0) ..< used {
			lim.work = budget
			short, _ := backend_outline(doc, lim, context.allocator)
			testing.expectf(t, short.status == .Work_Limit && short.items == nil, "fixture %d budget %d: %v", f, budget, short.status)
			release_outline(&short)
		}
		release_outline(&base)
	}
}

@(test)
outline_page_count_overflow :: proc(t: ^testing.T) {
	bytes := cycle_fixture()
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)
	huge := doc
	huge.count = u64(max(u32)) + 1
	r := outline(huge)
	testing.expect_value(t, r.status, Outline_Status.Overflow)
	testing.expect(t, r.items == nil)
	release_outline(&r)
	// Exactly representable counts still work (the document only has three pages).
	edge := doc
	edge.count = u64(max(u32))
	// A page walk over four billion indices exhausts a small work budget, which is a
	// deterministic status rather than a hang.
	lim := policy.DEFAULT_LIMITS
	lim.work = 1000
	r2, _ := backend_outline(edge, lim, context.allocator)
	testing.expect_value(t, r2.status, Outline_Status.Work_Limit)
	release_outline(&r2)
}

// ---------------------------------------------------------------------------------------
// Ownership, empties and document states

@(test)
outline_empty_and_invalid_documents :: proc(t: ^testing.T) {
	zero := outline(Document{})
	testing.expect_value(t, zero.status, Outline_Status.Invalid)
	testing.expect(t, zero.items == nil)
	release_outline(&zero)

	none := outline_pdf(nil, nil)
	defer delete(none)
	doc, ok := open_fixture(t, none)
	if ok {
		r := outline(doc)
		testing.expect_value(t, r.status, Outline_Status.Ok)
		testing.expect(t, r.items == nil && len(r.items) == 0)
		release_outline(&r)
		close(&doc)
		after := outline(doc)
		testing.expect_value(t, after.status, Outline_Status.Invalid)
		release_outline(&after)
	}

	catalog_only := make_pdf([]string{"<< /Type /Catalog /Pages 2 0 R >>", "<< /Type /Pages /Kids [3 0 R] /Count 1 >>", "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 10 10] >>"})
	defer delete(catalog_only)
	doc2, ok2 := open_fixture(t, catalog_only)
	if ok2 {
		r := outline(doc2)
		testing.expect_value(t, r.status, Outline_Status.Ok)
		testing.expect(t, r.items == nil)
		release_outline(&r)
		close(&doc2)
	}

	blank := outline_pdf([]string{"<< /Title ( ) /Next 8 0 R >>", "<< /Title <FEFF> >>"}, nil)
	defer delete(blank)
	doc3, ok3 := open_fixture(t, blank)
	if ok3 {
		r := outline(doc3)
		testing.expect_value(t, r.status, Outline_Status.Ok)
		testing.expect(t, r.items == nil)
		release_outline(&r)
		close(&doc3)
	}
}

@(test)
outline_zero_pages_has_titles_without_targets :: proc(t: ^testing.T) {
	bytes := outline_pdf([]string{"<< /Title (Only) /Dest [3 0 R] >>"}, nil, "", 0)
	defer delete(bytes)
	doc, facts := open_bytes(bytes)
	defer close(&doc)
	if facts.status != .Ok {
		// The platform may refuse a zero-page document; then no handle exists to read.
		testing.expect(t, doc == Document{})
		return
	}
	testing.expect_value(t, facts.page_count, u64(0))
	r := outline(doc)
	defer release_outline(&r)
	expect_rows(t, r, []Row{{"Only", 0, 0}})
}

@(test)
outline_metadata_only_and_input_mutation :: proc(t: ^testing.T) {
	bytes := cycle_fixture()
	doc, facts := open_bytes(bytes, {text = false})
	testing.expect_value(t, facts.status, Load_Status.Ok)
	testing.expect(t, doc.kit == nil)
	for &b in bytes {
		b = 0
	}
	delete(bytes)
	r := outline(doc)
	expect_rows(t, r, []Row{{"Intro", 0, 1}, {"Sub", 1, 2}, {"Chapter Two", 0, 2}})
	for item in r.items {
		testing.expect(t, item.has_page && u64(item.page) <= facts.page_count)
	}
	// Rows survive close and a repeated outline of an enabled-text document.
	close(&doc)
	testing.expect_value(t, r.items[1].title, "Sub")
	release_outline(&r)
	release_outline(&r)
	release_outline(nil)
	testing.expect(t, r.items == nil && r.allocator == mem.Allocator{})
}

@(test)
outline_release_tolerates_partial_and_zero :: proc(t: ^testing.T) {
	zero: Outline_Result
	release_outline(&zero)
	release_outline(&zero)
	partial := Outline_Result {
		status    = .No_Memory,
		allocator = context.allocator,
	}
	release_outline(&partial)
	release_outline(&partial)
	testing.expect(t, partial.items == nil && partial.status == .Ok)
}

encrypted_bytes :: proc(locked: bool) -> []u8 {
	data := CFDataCreateMutable(nil, 0)
	dict := CFDictionaryCreateMutable(nil, 0, nil, nil)
	owner := cast(rawptr)CF.StringCreateWithCString(nil, "owner-password", CF.StringEncoding(CF.StringBuiltInEncodings.UTF8))
	user := cast(rawptr)CF.StringCreateWithCString(nil, locked ? "user-password" : "", CF.StringEncoding(CF.StringBuiltInEncodings.UTF8))
	defer {
		CFRelease(user)
		CFRelease(owner)
		CFRelease(dict)
		CFRelease(data)
	}
	CFDictionarySetValue(dict, test_owner_key, owner)
	CFDictionarySetValue(dict, test_user_key, user)
	consumer := CGDataConsumerCreateWithCFData(data)
	defer CGDataConsumerRelease(consumer)
	box := Rect{0, 0, 100, 100}
	ctx := CGPDFContextCreate(consumer, &box, dict)
	CGPDFContextBeginPage(ctx, nil)
	CGPDFContextEndPage(ctx)
	CGPDFContextClose(ctx)
	CGContextRelease(ctx)
	n := CFDataGetLength(data)
	out := make([]u8, n)
	copy(out, CFDataGetBytePtr(data)[:n])
	return out
}

@(test)
outline_encrypted_policy :: proc(t: ^testing.T) {
	for locked in ([2]bool{false, true}) {
		bytes := encrypted_bytes(locked)
		defer delete(bytes)
		// Rejected by default: a zero handle has no outline.
		rejected, facts := open_bytes(bytes)
		testing.expect_value(t, facts.status, Load_Status.Encrypted)
		r := outline(rejected)
		testing.expect_value(t, r.status, Outline_Status.Invalid)
		release_outline(&r)
		close(&rejected)

		admitted, facts2 := open_bytes(bytes, {allow_unlocked_encrypted = true})
		if !locked {
			testing.expect_value(t, facts2.status, Load_Status.Ok)
			r2 := outline(admitted)
			testing.expect_value(t, r2.status, Outline_Status.Ok)
			testing.expect(t, r2.items == nil)
			release_outline(&r2)
		} else {
			testing.expect_value(t, facts2.status, Load_Status.Encrypted)
		}
		close(&admitted)
	}
}

// ---------------------------------------------------------------------------------------
// Allocation failure

growing_fixture :: proc(count: int) -> []u8 {
	items := make([]string, count, context.temp_allocator)
	names := strings.builder_make(context.temp_allocator)
	for k in 0 ..< count {
		next := ""
		if k + 1 < count {
			next = item_text(" /Next %d 0 R", 8 + k)
		}
		items[k] = item_text("<< /Title (Title %d) /Dest (n%d)%s >>", k, k, next)
		fmt.sbprintf(&names, "(n%d) [%d 0 R] ", k, 3 + k % 3)
	}
	tree := item_text("<< /Names [%s] >>", strings.to_string(names))
	return outline_pdf(items, []string{tree}, item_text("/Names << /Dests %d 0 R >>", 7 + count))
}

@(test)
outline_failure_injection_rolls_back_and_reuses_document :: proc(t: ^testing.T) {
	bytes := growing_fixture(40)
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)

	expected := make([]Row, 40, context.temp_allocator)
	for k in 0 ..< 40 {
		expected[k] = Row{item_text("Title %d", k), 0, u32(3 + k % 3) - 2}
	}
	probe: Counting
	a := counting_make(&probe, 0)
	good := outline(doc, a)
	expect_rows(t, good, expected)
	total := probe.count
	release_outline(&good)
	testing.expect_value(t, len(probe.sizes), 0)
	testing.expect_value(t, probe.bad_free, 0)
	counting_destroy(&probe)
	testing.expectf(t, total > 20, "only %d allocation requests", total)

	for at in 1 ..= total {
		c: Counting
		failing := counting_make(&c, at)
		r := outline(doc, failing)
		testing.expectf(t, r.status == .No_Memory, "request %d: %v", at, r.status)
		testing.expect(t, r.items == nil)
		release_outline(&r)
		testing.expectf(t, len(c.sizes) == 0 && c.bad_free == 0, "request %d: %d blocks leaked, %d bad frees", at, len(c.sizes), c.bad_free)
		counting_destroy(&c)
		// The same document is reusable after each failure.
		again := outline(doc)
		expect_rows(t, again, expected)
		release_outline(&again)
	}
}
