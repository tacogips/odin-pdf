package main

// Replays Quint ITF traces of proofs/outline.qnt through the production walker. The
// initial state supplies inputs only; every later state is reached by calling
// outline_policy.walker_step and compared against the model: pending order, visited
// identities, emitted rows, counters, status and phase. Terminal states also publish
// through walker_finish and check rollback with a tracking allocator.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import policy "../../outline_policy"
import q "../../vendor/raven/quint-odin"

Graph :: struct {
	firsts, nexts, lens, pages: [dynamic]int,
	kinds:                      [dynamic]string,
	buffer:                     [64]u8,
}

field :: proc(r: q.Record, name: string) -> (q.Value, bool) {
	return q.record_get(r, name)
}

number :: proc(r: q.Record, name: string, $T: typeid) -> (T, bool) {
	v, ok := field(r, name)
	if !ok {return 0, false}
	n, err := q.expect_int(v, T)
	return n, err == nil
}

text :: proc(r: q.Record, name: string) -> (string, bool) {
	v, ok := field(r, name)
	if !ok {return "", false}
	s, err := q.expect_string(v)
	return s, err == nil
}

int_list :: proc(r: q.Record, name: string, out: ^[dynamic]int) -> bool {
	v, ok := field(r, name)
	if !ok {return false}
	list, err := q.expect_list(v)
	if err != nil {return false}
	for e in list {
		n, nerr := q.expect_int(e, int)
		if nerr != nil {return false}
		append(out, n)
	}
	return true
}

record_ints :: proc(v: q.Value, names: []string, out: []int) -> bool {
	rec, err := q.expect_record(v)
	if err != nil || len(names) != len(out) {return false}
	for name, i in names {
		x, ok := number(rec, name, int)
		if !ok {return false}
		out[i] = x
	}
	return true
}

fake_load :: proc(data: rawptr, _: ^policy.Walker, handle: u64) -> policy.Node {
	g := cast(^Graph)data
	i := int(handle) - 1
	node := policy.Node {
		first = u64(g.firsts[i]),
		next  = u64(g.nexts[i]),
	}
	switch g.kinds[i] {
	case "text", "blank":
		fill := u8('x') if g.kinds[i] == "text" else u8(' ')
		n := g.lens[i]
		for k in 0 ..< n {
			g.buffer[k] = fill
		}
		node.has_title = true
		node.title = g.buffer[:n]
	}
	return node
}

fake_resolve :: proc(data: rawptr, _: ^policy.Walker, handle: u64) -> (u32, bool) {
	g := cast(^Graph)data
	page := g.pages[int(handle) - 1]
	return u32(page), page != 0
}

fail :: proc(path: string, step: int, format: string, args: ..any) -> bool {
	fmt.eprintf("%s step %d: ", path, step)
	fmt.eprintfln(format, ..args)
	return false
}

rows_match :: proc(items: []policy.Item, expected: q.Value) -> bool {
	list, err := q.expect_list(expected)
	if err != nil || len(list) != len(items) {return false}
	for e, i in list {
		vals: [3]int
		if !record_ints(e, []string{"d", "len", "page"}, vals[:]) {return false}
		it := items[i]
		if int(it.depth) != vals[0] || len(it.title) != vals[1] {return false}
		for b in transmute([]u8)it.title {
			if b != 'x' {return false}
		}
		if vals[2] == 0 {
			if it.has_page || it.page != 0 {return false}
		} else if !it.has_page || int(it.page) != vals[2] {
			return false
		}
	}
	return true
}

// Reads the graph and limits from the initial state. The caller owns the graph's arrays,
// which are filled even when validation fails part-way.
parse_trace_inputs :: proc(init: q.Record, path: string, g: ^Graph) -> (limits: policy.Limits, ok: bool) {
	kinds_value, kok := field(init, "kinds")
	if !kok {return {}, fail(path, 0, "missing kinds")}
	klist, kerr := q.expect_list(kinds_value)
	if kerr != nil {return {}, fail(path, 0, "invalid kinds")}
	for k in klist {
		s, serr := q.expect_string(k)
		if serr != nil {return {}, fail(path, 0, "invalid kind")}
		append(&g.kinds, s)
	}
	if !int_list(init, "firsts", &g.firsts) || !int_list(init, "nexts", &g.nexts) || !int_list(init, "lens", &g.lens) || !int_list(init, "pages", &g.pages) {
		return {}, fail(path, 0, "invalid graph inputs")
	}
	n := len(g.kinds)
	if len(g.firsts) != n || len(g.nexts) != n || len(g.lens) != n || len(g.pages) != n {
		return {}, fail(path, 0, "ragged graph")
	}
	for i in 0 ..< n {
		if g.lens[i] < 0 || g.lens[i] > len(g.buffer) || g.firsts[i] < 0 || g.firsts[i] > n || g.nexts[i] < 0 || g.nexts[i] > n {
			return {}, fail(path, 0, "graph value out of range")
		}
	}
	lr, rok := number(init, "lim_rows", int)
	lb, bok := number(init, "lim_bytes", u64)
	lw, wok := number(init, "lim_work", u64)
	ld, dok := number(init, "lim_depth", int)
	if !rok || !bok || !wok || !dok {return {}, fail(path, 0, "invalid limits")}
	return policy.Limits {
			rows = lr,
			title_bytes = lb,
			work = lw,
			item_depth = ld,
			name_depth = policy.MAX_NAME_DEPTH,
		},
		true
}

// Compares counters, pending frames, visited identities and emitted rows with the model.
check_step_state :: proc(w: ^policy.Walker, row: q.Record, phase, path: string, step: int) -> bool {
	i := step
	expected_status, sok := text(row, "status")
	expected_phase, pok := text(row, "phase")
	expected_work, wkok := number(row, "work", u64)
	expected_bytes, ybok := number(row, "byte_count", u64)
	if !sok || !pok || !wkok || !ybok {return fail(path, i, "malformed counters")}
	if fmt.tprintf("%v", w.status) != expected_status || phase != expected_phase || w.work != expected_work || w.totals.bytes != expected_bytes {
		return fail(path, i, "state mismatch: counters expected status %s phase %s work %d bytes %d actual %v %s %d %d", expected_status, expected_phase, expected_work, expected_bytes, w.status, phase, w.work, w.totals.bytes)
	}
	pending_value, pfound := field(row, "pending")
	plist, perr := q.expect_list(pending_value)
	if !pfound || perr != nil || len(plist) != len(w.pending) {
		return fail(path, i, "state mismatch: pending length %d, production %d", len(plist), len(w.pending))
	}
	for e, k in plist {
		vals: [2]int
		if !record_ints(e, []string{"h", "d"}, vals[:]) || u64(vals[0]) != w.pending[k].handle || vals[1] != int(w.pending[k].depth) {
			return fail(path, i, "state mismatch: pending frame %d", k)
		}
	}
	visited_value, vfound := field(row, "visited")
	vset, verr := q.expect_set(visited_value)
	if !vfound || verr != nil {return fail(path, i, "malformed visited")}
	want := make([dynamic]int)
	defer delete(want)
	for e in vset {
		x, xerr := q.expect_int(e, int)
		if xerr != nil {return fail(path, i, "malformed visited member")}
		append(&want, x)
	}
	have := make([dynamic]int)
	defer delete(have)
	for key in w.visited.keys {
		if key != 0 {
			append(&have, int(key))
		}
	}
	slice.sort(want[:])
	slice.sort(have[:])
	if !slice.equal(want[:], have[:]) {
		return fail(path, i, "state mismatch: visited expected %v actual %v", want[:], have[:])
	}
	rows_value, rfound := field(row, "rows")
	if !rfound || !rows_match(w.items[:], rows_value) {
		return fail(path, i, "state mismatch: emitted rows")
	}
	if w.totals.rows != len(w.items) {
		return fail(path, i, "state mismatch: row counter %d for %d rows", w.totals.rows, len(w.items))
	}
	return true
}

replay :: proc(path: string) -> bool {
	trace: q.Trace
	err, ioerr := q.read_trace(&trace, path, context.allocator)
	if ioerr != nil || err != nil {
		fmt.eprintfln("%s: read/parse error: %v %v", path, ioerr, err)
		return false
	}
	defer q.destroy_trace(&trace)
	if len(trace.states) == 0 {
		fmt.eprintfln("%s: missing states", path)
		return false
	}
	init, ok := trace.states[0].(q.Record)
	if !ok {return false}

	g: Graph
	defer {
		delete(g.firsts)
		delete(g.nexts)
		delete(g.lens)
		delete(g.pages)
		delete(g.kinds)
	}
	limits, inputs_ok := parse_trace_inputs(init, path, &g)
	if !inputs_ok {return false}
	n := len(g.kinds)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	allocator := mem.tracking_allocator(&track)

	w: policy.Walker
	policy.walker_init(&w, limits, allocator)
	src := policy.Source {
		data    = &g,
		load    = fake_load,
		resolve = fake_resolve,
	}
	finished := false
	names := []string{"firsts", "nexts", "kinds", "lens", "pages", "lim_rows", "lim_bytes", "lim_work", "lim_depth"}
	previous_phase := ""
	for value, i in trace.states {
		row, rowok := value.(q.Record)
		if !rowok {return false}
		for name in names {
			a, aok := field(init, name)
			b, bfound := field(row, name)
			if !aok || !bfound || !q.value_equal(a, b) {
				return fail(path, i, "input %s changed", name)
			}
		}
		op, opok := text(row, "op")
		if !opok || (i == 0 && op != "init") || (i > 0 && op != "step") || finished {
			return fail(path, i, "invalid action")
		}
		if i == 0 {
			if n > 0 {
				policy.walker_start(&w, 1)
			}
		} else {
			if previous_phase != "Running" {
				return fail(path, i, "step from a non-running phase")
			}
			policy.walker_step(&w, src)
		}
		// Observed production state.
		phase := "Running"
		if w.status != .Ok {
			phase = "Failed"
		} else if len(w.pending) == 0 {
			phase = "Done"
		}
		expected_status, sok := text(row, "status")
		expected_phase, pok := text(row, "phase")
		if !sok || !pok {return fail(path, i, "malformed counters")}
		if !check_step_state(&w, row, phase, path, i) {return false}
		published_value, qfound := field(row, "published")
		if !qfound {return fail(path, i, "missing published")}
		if phase == "Running" {
			plist2, e2 := q.expect_list(published_value)
			if e2 != nil || len(plist2) != 0 {return fail(path, i, "state mismatch: rows published early")}
		} else {
			// Terminal: publish or roll back and require no leaked or double-freed block.
			items, status := policy.walker_finish(&w)
			finished = true
			if status != w.status || fmt.tprintf("%v", status) != expected_status {
				return fail(path, i, "state mismatch: terminal status %v", status)
			}
			if !rows_match(items, published_value) {
				return fail(path, i, "state mismatch: published rows")
			}
			if status != .Ok && items != nil {
				return fail(path, i, "state mismatch: rows published after failure")
			}
			for it in items {
				delete(it.title, allocator)
			}
			delete(items, allocator)
			if len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 {
				return fail(path, i, "state mismatch: %d leaked blocks, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
			}
		}
		previous_phase = expected_phase
	}
	if !finished {
		// A bounded random trace may stop mid-walk; release the live walker and require
		// that nothing leaks.
		policy.walker_destroy(&w)
		if len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 {
			return fail(path, len(trace.states), "state mismatch: %d leaked blocks after a partial walk", len(track.allocation_map))
		}
	}
	return true
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: replay TRACE...")
		os.exit(2)
	}
	for path in os.args[1:] {
		if !replay(path) {
			os.exit(1)
		}
	}
}
