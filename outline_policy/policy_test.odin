#+test
package outline_policy

import "base:runtime"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Allocator that counts requests, refuses the Nth, and checks every free against the
// original allocation size.

Counting :: struct {
	backing:  runtime.Allocator,
	fail_at:  int, // 1-based request to refuse, zero never
	count:    int,
	bad_free: int,
	sizes:    map[rawptr]int,
}

counting_make :: proc(c: ^Counting, fail_at: int) -> runtime.Allocator {
	c.backing = runtime.heap_allocator()
	c.fail_at = fail_at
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
// Titles

Title_Case :: struct {
	raw:      []u8,
	expected: []u8,
}

@(test)
title_decoding_matrix :: proc(t: ^testing.T) {
	cases := [?]Title_Case {
		{[]u8{'I', 'n', 't', 'r', 'o'}, []u8{'I', 'n', 't', 'r', 'o'}},
		// UTF-16BE CJK
		{[]u8{0xfe, 0xff, 0x65, 0xe5, 0x67, 0x2c}, []u8{0xe6, 0x97, 0xa5, 0xe6, 0x9c, 0xac}},
		// four-byte surrogate pair
		{[]u8{0xfe, 0xff, 0xd8, 0x3d, 0xde, 0x00}, []u8{0xf0, 0x9f, 0x98, 0x80}},
		// isolated high surrogate then A
		{[]u8{0xfe, 0xff, 0xd8, 0x00, 0x00, 0x41}, []u8{0xef, 0xbf, 0xbd, 'A'}},
		// isolated low surrogate
		{[]u8{0xfe, 0xff, 0xdc, 0x00}, []u8{0xef, 0xbf, 0xbd}},
		// high surrogate at the end
		{[]u8{0xfe, 0xff, 0x00, 0x41, 0xd8, 0x00}, []u8{'A', 0xef, 0xbf, 0xbd}},
		// odd trailing byte discarded
		{[]u8{0xfe, 0xff, 0x00, 0x41, 0x42}, []u8{'A'}},
		// mark only, mark plus whitespace, mark plus odd byte
		{[]u8{0xfe, 0xff}, nil},
		{[]u8{0xfe, 0xff, 0x00, 0x20}, nil},
		{[]u8{0xfe, 0xff, 0x41}, nil},
		// ideographic space trimmed on both sides
		{[]u8{0xfe, 0xff, 0x30, 0x00, 0x00, 0x41, 0x30, 0x00}, []u8{'A'}},
		// UTF-8 mark with an invalid byte between valid ones
		{[]u8{0xef, 0xbb, 0xbf, 'A', 0xff, 'B'}, []u8{'A', 0xef, 0xbf, 0xbd, 'B'}},
		{[]u8{0xef, 0xbb, 0xbf}, nil},
		{[]u8{0xef, 0xbb, 0xbf, 0xc3}, []u8{0xef, 0xbf, 0xbd}},
		{[]u8{0xef, 0xbb, 0xbf, 0xc3, 0xa9}, []u8{0xc3, 0xa9}},
		// valid unmarked UTF-8 is preserved
		{[]u8{0xc3, 0xa9}, []u8{0xc3, 0xa9}},
		// every byte of an invalid string maps to its same-valued scalar
		{[]u8{'A', 0xe9}, []u8{'A', 0xc3, 0xa9}},
		{[]u8{0xff}, []u8{0xc3, 0xbf}},
		{[]u8{0xef, 0xbb, 'A'}, []u8{0xc3, 0xaf, 0xc2, 0xbb, 'A'}},
		// trimming: Unicode White_Space only
		{[]u8{' ', ' ', 'x', '\t', '\n'}, []u8{'x'}},
		{[]u8{0xc2, 0xa0, 'A', 0xc2, 0xa0}, []u8{'A'}},
		{[]u8{' ', ' ', ' '}, nil},
		{[]u8{0xe2, 0x80, 0x8b, 'A'}, []u8{0xe2, 0x80, 0x8b, 'A'}}, // zero-width space is not White_Space
		{[]u8{}, nil},
		// embedded NUL is a character
		{[]u8{'A', 0, 'B'}, []u8{'A', 0, 'B'}},
		{[]u8{0, 'A'}, []u8{0, 'A'}},
		{[]u8{0xfe, 0xff, 0x00, 0x41, 0x00, 0x00, 0x00, 0x42}, []u8{'A', 0, 'B'}},
	}
	for c, i in cases {
		m := title_measure(c.raw)
		testing.expectf(t, m.bytes == len(c.expected), "case %d: measured %d, expected %d", i, m.bytes, len(c.expected))
		// Guard bytes around an exact-size destination must stay untouched.
		storage: [64]u8
		for &b in storage {
			b = 0xaa
		}
		testing.expect(t, m.bytes + 2 <= len(storage))
		if m.bytes + 2 > len(storage) {
			continue
		}
		title_fill(c.raw, m, storage[1:1 + m.bytes])
		testing.expectf(t, storage[0] == 0xaa && storage[1 + m.bytes] == 0xaa, "case %d: wrote outside the destination", i)
		for k in 0 ..< len(c.expected) {
			testing.expectf(t, storage[1 + k] == c.expected[k], "case %d byte %d", i, k)
		}
	}
}

// ---------------------------------------------------------------------------------------
// Charge and admission

@(test)
charge_never_wraps :: proc(t: ^testing.T) {
	work := u64(0)
	testing.expect(t, charge(&work, 0, 0) && work == 0)
	testing.expect(t, !charge(&work, 0, 1) && work == 0)
	work = 5
	testing.expect(t, charge(&work, 6, 1) && work == 6)
	testing.expect(t, !charge(&work, 6, 1) && work == 6)
	work = max(u64) - 1
	testing.expect(t, !charge(&work, max(u64), 2) && work == max(u64) - 1)
	testing.expect(t, charge(&work, max(u64), 1) && work == max(u64))
	testing.expect(t, !charge(&work, max(u64), 1) && work == max(u64))
	testing.expect(t, !charge(&work, max(u64), max(u64)) && work == max(u64))
	work = 0
	testing.expect(t, charge(&work, max(u64), max(u64)) && work == max(u64))
}

@(test)
admission_boundaries :: proc(t: ^testing.T) {
	lim := Limits {
		rows        = 3,
		title_bytes = 10,
	}
	// Rows: the cap itself is admitted as the third row, the fourth is refused.
	testing.expect_value(t, admit(Totals{2, 0}, lim, 1), Status.Ok)
	testing.expect_value(t, admit(Totals{3, 0}, lim, 1), Status.Entry_Limit)
	testing.expect_value(t, admit(Totals{0, 0}, Limits{rows = 0, title_bytes = 10}, 1), Status.Entry_Limit)
	// Bytes: minus one, exact and plus one against the cumulative cap.
	testing.expect_value(t, admit(Totals{0, 4}, lim, 5), Status.Ok)
	testing.expect_value(t, admit(Totals{0, 4}, lim, 6), Status.Ok)
	testing.expect_value(t, admit(Totals{0, 4}, lim, 7), Status.Byte_Limit)
	testing.expect_value(t, admit(Totals{0, 10}, lim, 0), Status.Ok)
	testing.expect_value(t, admit(Totals{0, 10}, lim, 1), Status.Byte_Limit)
	// Rows win over bytes when both are exceeded.
	testing.expect_value(t, admit(Totals{3, 10}, lim, 11), Status.Entry_Limit)
	// No wrap at the extremes of the byte counters.
	big := Limits {
		rows        = 10,
		title_bytes = max(u64),
	}
	testing.expect_value(t, admit(Totals{0, max(u64) - 1}, big, 1), Status.Ok)
	testing.expect_value(t, admit(Totals{0, max(u64) - 1}, big, 2), Status.Byte_Limit)
	testing.expect_value(t, admit(Totals{0, max(u64)}, big, 1), Status.Byte_Limit)
	testing.expect_value(t, admit(Totals{0, 0}, big, max(u64)), Status.Overflow)
	// Increments are exact.
	next := commit(Totals{7, 100}, 23)
	testing.expect(t, next.rows == 8 && next.bytes == 123)
	testing.expect_value(t, DEFAULT_LIMITS.rows, 20_000)
	testing.expect_value(t, DEFAULT_LIMITS.title_bytes, u64(16 * 1024 * 1024))
	testing.expect_value(t, DEFAULT_LIMITS.work, u64(64_000_000))
	testing.expect_value(t, DEFAULT_LIMITS.item_depth, 15)
	testing.expect_value(t, DEFAULT_LIMITS.name_depth, 63)
}

// ---------------------------------------------------------------------------------------
// Tables

@(test)
name_table_exact_keys :: proc(t: ^testing.T) {
	table: Name_Table
	name_table_init(&table, context.allocator)
	defer name_table_destroy(&table)
	nul := []u8{'a', 0, 'b'}
	testing.expect_value(t, name_set(&table, []u8{'a'}, 1), Status.Ok)
	testing.expect_value(t, name_set(&table, nul, 2), Status.Ok)
	testing.expect_value(t, name_set(&table, nil, 3), Status.Ok)
	testing.expect_value(t, name_set(&table, []u8{'a', 0}, 4), Status.Ok)
	page, ok := name_get(&table, []u8{'a'})
	testing.expect(t, ok && page == 1)
	page, ok = name_get(&table, nul)
	testing.expect(t, ok && page == 2)
	page, ok = name_get(&table, []u8{})
	testing.expect(t, ok && page == 3)
	page, ok = name_get(&table, []u8{'a', 0})
	testing.expect(t, ok && page == 4)
	_, ok = name_get(&table, []u8{'a', 0, 'c'})
	testing.expect(t, !ok)
	// The last binding wins; the table does not grow.
	testing.expect_value(t, name_set(&table, nul, 9), Status.Ok)
	page, ok = name_get(&table, nul)
	testing.expect(t, ok && page == 9 && len(table.entries) == 4)
	// Growth keeps every binding.
	for i in 0 ..< 200 {
		key := []u8{'k', u8(i), u8(i >> 1)}
		testing.expect_value(t, name_set(&table, key, u32(i + 10)), Status.Ok)
	}
	for i in 0 ..< 200 {
		key := []u8{'k', u8(i), u8(i >> 1)}
		page, ok = name_get(&table, key)
		testing.expect(t, ok && page == u32(i + 10))
	}
}

@(test)
id_map_first_wins_and_rejects_zero :: proc(t: ^testing.T) {
	m: Id_Map
	id_map_init(&m, context.allocator)
	defer id_map_destroy(&m)
	_, st := id_map_insert(&m, 0, 1, false)
	testing.expect_value(t, st, Status.Invalid)
	inserted: bool
	inserted, st = id_map_insert(&m, 7, 1, false)
	testing.expect(t, inserted && st == .Ok)
	inserted, st = id_map_insert(&m, 7, 2, false)
	testing.expect(t, !inserted && st == .Ok)
	v, ok := id_map_get(&m, 7)
	testing.expect(t, ok && v == 1)
	inserted, st = id_map_insert(&m, 7, 3, true)
	v, ok = id_map_get(&m, 7)
	testing.expect(t, !inserted && ok && v == 3)
	for i in u64(1) ..= 100 {
		id_map_insert(&m, i * 4096, u32(i), false)
	}
	for i in u64(1) ..= 100 {
		v, ok = id_map_get(&m, i * 4096)
		testing.expect(t, ok && v == u32(i))
	}
	_, ok = id_map_get(&m, 12345)
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------------------
// Walker over an abstract graph. Handles are one-based indices.

Fake_Node :: struct {
	first, next: u64,
	title:       string,
	has_title:   bool,
	page:        u32, // zero is unresolved
}

fake_load :: proc(data: rawptr, _: ^Walker, handle: u64) -> Node {
	nodes := cast(^[]Fake_Node)data
	n := nodes[handle - 1]
	return Node{first = n.first, next = n.next, title = transmute([]u8)n.title, has_title = n.has_title}
}

fake_resolve :: proc(data: rawptr, _: ^Walker, handle: u64) -> (u32, bool) {
	nodes := cast(^[]Fake_Node)data
	n := nodes[handle - 1]
	return n.page, n.page != 0
}

run_graph :: proc(nodes: []Fake_Node, limits: Limits, a: runtime.Allocator) -> (items: []Item, status: Status, work: u64) {
	local := nodes
	w: Walker
	walker_init(&w, limits, a)
	walker_start(&w, 1)
	walker_run(&w, Source{data = &local, load = fake_load, resolve = fake_resolve})
	work = w.work
	items, status = walker_finish(&w)
	return
}

free_items :: proc(items: []Item, a: runtime.Allocator) {
	for it in items {
		delete(it.title, a)
	}
	delete(items, a)
}

summary :: proc(items: []Item, a: runtime.Allocator) -> string {
	out := make([dynamic]u8, 0, 64, a)
	defer delete(out)
	for it, i in items {
		if i > 0 {
			append(&out, ';')
		}
		append(&out, ..transmute([]u8)it.title)
		append(&out, '@')
		append(&out, u8('0' + it.depth))
		if it.has_page {
			append(&out, 'p')
			append(&out, u8('0' + it.page))
		}
	}
	return string(clone_bytes(out[:], a))
}

clone_bytes :: proc(b: []u8, a: runtime.Allocator) -> []u8 {
	out := make([]u8, len(b), a)
	copy(out, b)
	return out
}

DEFAULT :: DEFAULT_LIMITS

@(test)
walk_is_preorder_with_outer_resumption :: proc(t: ^testing.T) {
	// A(page 1) { B(page 2) { C } D } then E. A.next = E; B.next = D.
	nodes := []Fake_Node {
		{first = 2, next = 5, title = "A", has_title = true, page = 1},
		{first = 3, next = 4, title = "B", has_title = true, page = 2},
		{title = "C", has_title = true},
		{title = "D", has_title = true, page = 2},
		{title = "E", has_title = true, page = 1},
	}
	items, status, _ := run_graph(nodes, DEFAULT, context.allocator)
	defer free_items(items, context.allocator)
	testing.expect_value(t, status, Status.Ok)
	s := summary(items, context.allocator)
	defer delete(s)
	testing.expect_value(t, s, "A@0p1;B@1p2;C@2;D@1p2;E@0p1")
}

@(test)
walk_cycles_blank_parents_and_shared_children :: proc(t: ^testing.T) {
	// 1 has a blank title; its child 2 loops back to 1 and its sibling 3 repeats child 2.
	nodes := []Fake_Node {
		{first = 2, next = 3, title = "  \t", has_title = true},
		{first = 0, next = 1, title = "Sub", has_title = true, page = 2},
		{first = 2, next = 0, title = "Two", has_title = true, page = 2},
	}
	items, status, _ := run_graph(nodes, DEFAULT, context.allocator)
	defer free_items(items, context.allocator)
	testing.expect_value(t, status, Status.Ok)
	s := summary(items, context.allocator)
	defer delete(s)
	// The repeated item 1 ends the chain after Sub; Two resumes at depth zero and its
	// shared child (already visited) adds nothing.
	testing.expect_value(t, s, "Sub@1p2;Two@0p2")

	// Missing title rows still allow children and siblings.
	nodes2 := []Fake_Node{{first = 2, next = 3}, {title = "kid", has_title = true}, {title = "sib", has_title = true}}
	items2, st2, _ := run_graph(nodes2, DEFAULT, context.allocator)
	defer free_items(items2, context.allocator)
	s2 := summary(items2, context.allocator)
	defer delete(s2)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, s2, "kid@1;sib@0")
}

@(test)
walk_depth_window :: proc(t: ^testing.T) {
	// A chain of 18 first-children; each node has a titled sibling after it.
	count := 18
	nodes := make([]Fake_Node, 2 * count)
	defer delete(nodes)
	for i in 0 ..< count {
		nodes[i] = Fake_Node {
			first     = u64(i + 2) if i + 1 < count else 0,
			next      = u64(count + i + 1),
			title     = "n",
			has_title = true,
		}
		nodes[count + i] = Fake_Node{title = "s", has_title = true}
	}
	items, status, _ := run_graph(nodes, DEFAULT, context.allocator)
	defer free_items(items, context.allocator)
	testing.expect_value(t, status, Status.Ok)
	deepest := u16(0)
	siblings := 0
	for it in items {
		deepest = max(deepest, it.depth)
		if it.title == "s" {
			siblings += 1
		}
	}
	// Depth 15 is kept, depth 16 and deeper are pruned; every reachable sibling survives.
	testing.expect_value(t, deepest, u16(15))
	testing.expect_value(t, len(items), 16 + 16)
	testing.expect_value(t, siblings, 16)
}

@(test)
walk_caps_are_atomic :: proc(t: ^testing.T) {
	nodes := []Fake_Node {
		{next = 2, title = "aa", has_title = true},
		{next = 3, title = "bb", has_title = true},
		{title = "cc", has_title = true},
	}
	for rows in 0 ..< 5 {
		items, status, _ := run_graph(nodes, Limits{rows = rows, title_bytes = 100, work = 1000, item_depth = 15}, context.allocator)
		if rows >= 3 {
			testing.expect_value(t, status, Status.Ok)
			testing.expect_value(t, len(items), 3)
		} else {
			testing.expect_value(t, status, Status.Entry_Limit)
			testing.expect(t, items == nil)
		}
		free_items(items, context.allocator)
	}
	for bytes in u64(0) ..< 8 {
		items, status, _ := run_graph(nodes, Limits{rows = 10, title_bytes = bytes, work = 1000, item_depth = 15}, context.allocator)
		if bytes >= 6 {
			testing.expect_value(t, status, Status.Ok)
			testing.expect_value(t, len(items), 3)
		} else {
			testing.expect_value(t, status, Status.Byte_Limit)
			testing.expect(t, items == nil)
		}
		free_items(items, context.allocator)
	}
}

@(test)
walk_work_is_exact :: proc(t: ^testing.T) {
	// Chain A -> B -> C of one-byte titles. Independent total:
	//   start edge 1 + 3 nodes * (NODE_COST 2 + 1 title byte) + 2 next edges = 12.
	nodes := []Fake_Node{{next = 2, title = "A", has_title = true}, {next = 3, title = "B", has_title = true}, {title = "C", has_title = true}}
	limits := DEFAULT
	items, status, work := run_graph(nodes, limits, context.allocator)
	testing.expect_value(t, status, Status.Ok)
	testing.expect_value(t, work, u64(12))
	free_items(items, context.allocator)
	limits.work = 12
	items, status, work = run_graph(nodes, limits, context.allocator)
	testing.expect_value(t, status, Status.Ok)
	testing.expect_value(t, len(items), 3)
	free_items(items, context.allocator)
	limits.work = 11
	items, status, work = run_graph(nodes, limits, context.allocator)
	testing.expect_value(t, status, Status.Work_Limit)
	testing.expect(t, items == nil)
	free_items(items, context.allocator)
	limits.work = 0
	items, status, _ = run_graph(nodes, limits, context.allocator)
	testing.expect_value(t, status, Status.Work_Limit)

	// An untitled, repeated walk is still charged: 1 + 2 + 1 (loop edge) + 2 for the repeat.
	loop := []Fake_Node{{next = 1}}
	limits = DEFAULT
	_, status, work = run_graph(loop, limits, context.allocator)
	testing.expect_value(t, status, Status.Ok)
	testing.expect_value(t, work, u64(1 + 2 + 1 + 2))
	limits.work = 5
	_, status, _ = run_graph(loop, limits, context.allocator)
	testing.expect_value(t, status, Status.Work_Limit)
	limits.work = 6
	_, status, _ = run_graph(loop, limits, context.allocator)
	testing.expect_value(t, status, Status.Ok)
}

@(test)
walk_failure_injection_rolls_back :: proc(t: ^testing.T) {
	nodes := make([]Fake_Node, 40)
	defer delete(nodes)
	for i in 0 ..< 40 {
		nodes[i] = Fake_Node {
			first     = u64(i + 2) if i % 5 == 0 && i + 2 <= 40 else 0,
			next      = u64(i + 2) if i + 2 <= 40 && i % 5 != 0 else 0,
			title     = "Title",
			has_title = true,
			page      = 1,
		}
	}
	probe: Counting
	items, status, _ := run_graph(nodes, DEFAULT, counting_make(&probe, 0))
	testing.expect_value(t, status, Status.Ok)
	testing.expect(t, len(items) > 10)
	total := probe.count
	free_items(items, runtime.Allocator{procedure = counting_proc, data = &probe})
	testing.expect_value(t, probe.bad_free, 0)
	testing.expect_value(t, len(probe.sizes), 0)
	counting_destroy(&probe)
	testing.expect(t, total > 20)
	for at in 1 ..= total {
		c: Counting
		a := counting_make(&c, at)
		got, st, _ := run_graph(nodes, DEFAULT, a)
		testing.expectf(t, st == .No_Memory, "request %d: %v", at, st)
		testing.expect(t, got == nil)
		testing.expectf(t, len(c.sizes) == 0 && c.bad_free == 0, "request %d leaked %d blocks, %d bad frees", at, len(c.sizes), c.bad_free)
		counting_destroy(&c)
	}
}

@(test)
destroy_is_idempotent :: proc(t: ^testing.T) {
	w: Walker
	walker_destroy(&w)
	walker_destroy(&w)
	walker_init(&w, DEFAULT, context.allocator)
	walker_destroy(&w)
	walker_destroy(&w)
	items, status := walker_finish(&w)
	testing.expect(t, items == nil && status == .Ok)
}
