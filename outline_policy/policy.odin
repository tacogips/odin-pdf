// Portable, allocation-aware policy for the read-only PDF outline walk. Nothing here imports
// or names a native type. A native adapter supplies node facts through `Source`; this package
// owns identity sets, admission, work accounting, ordering and rollback.
//
// proofs/Outline.lean proves `charge` and `admit`. proofs/outline.qnt models `walker_step`, and
// tests/outline_replay replays its traces on this code. scripts/check_outline.py mutates three
// lines of this file by their exact text; change both together.
package outline_policy

import "base:runtime"

MAX_ITEM_DEPTH :: 15 // inclusive: depths 0 through 15
MAX_NAME_DEPTH :: 63 // inclusive: name-tree nodes at depths 0 through 63
MAX_ROWS :: 20_000
MAX_TITLE_BYTES :: u64(16 * 1024 * 1024)
MAX_WORK :: u64(64_000_000)

// A node attempt debits NODE_COST (the attempt and its fixed identity-table cost). Each edge
// attempt, dictionary access and array slot debits one; raw key and title bytes debit one each.
NODE_COST :: u64(2)

Status :: enum u8 {
	Ok,
	Invalid,
	No_Memory,
	Entry_Limit,
	Byte_Limit,
	Work_Limit,
	Overflow,
}

Item :: struct {
	title:    string, // owned UTF-8, never empty
	depth:    u16,
	has_page: bool,
	page:     u32, // one-based when has_page, otherwise zero
}

Limits :: struct {
	rows:        int,
	title_bytes: u64,
	work:        u64,
	item_depth:  int,
	name_depth:  int,
}

DEFAULT_LIMITS :: Limits {
	rows        = MAX_ROWS,
	title_bytes = MAX_TITLE_BYTES,
	work        = MAX_WORK,
	item_depth  = MAX_ITEM_DEPTH,
	name_depth  = MAX_NAME_DEPTH,
}

Totals :: struct {
	rows:  int,
	bytes: u64,
}

// Debit n units. Never wraps: the subtraction is guarded and work never exceeds limit.
charge :: proc "contextless" (work: ^u64, limit, n: u64) -> bool {
	used := min(work^, limit)
	if n > limit - used {
		return false
	}
	work^ = used + n
	return true
}

// Admission of one eligible row of `n` title bytes. The row cap is checked first, then the
// byte cap by subtraction, then representability of the allocation sizes.
admit :: proc "contextless" (t: Totals, lim: Limits, n: u64) -> Status {
	if t.rows < 0 || t.rows >= lim.rows {
		return .Entry_Limit
	}
	used := min(t.bytes, lim.title_bytes)
	if n > lim.title_bytes - used {
		return .Byte_Limit
	}
	if n > u64(max(int)) || t.rows >= max(int) / size_of(Item) - 1 {
		return .Overflow
	}
	return .Ok
}

commit :: proc "contextless" (t: Totals, n: u64) -> Totals {
	return Totals{rows = t.rows + 1, bytes = t.bytes + n}
}

// ---------------------------------------------------------------------------------------
// Walker

Frame :: struct {
	handle: u64, // opaque nonzero node identity chosen by the adapter
	depth:  u16,
}

Node :: struct {
	first, next: u64, // zero when absent or mistyped
	title:       []u8, // raw PDF string bytes, borrowed for this step
	has_title:   bool,
}

Source :: struct {
	data:    rawptr,
	load:    proc(data: rawptr, w: ^Walker, handle: u64) -> Node,
	resolve: proc(data: rawptr, w: ^Walker, handle: u64) -> (page: u32, ok: bool),
}

Walker :: struct {
	allocator: runtime.Allocator,
	limits:    Limits,
	status:    Status,
	work:      u64,
	totals:    Totals,
	visited:   Id_Map,
	pending:   [dynamic]Frame, // top is the last element
	items:     [dynamic]Item,
}

// Does not allocate.
walker_init :: proc(w: ^Walker, limits: Limits, a: runtime.Allocator) {
	w^ = {}
	w.allocator = a
	w.limits = limits
	w.pending = make([dynamic]Frame, 0, 0, a)
	w.items = make([dynamic]Item, 0, 0, a)
	id_map_init(&w.visited, a)
}

walker_fail :: proc(w: ^Walker, s: Status) {
	if w.status == .Ok {
		w.status = s
	}
}

walker_charge :: proc(w: ^Walker, n: u64) -> bool {
	if w.status != .Ok {
		return false
	}
	if !charge(&w.work, w.limits.work, n) {
		w.status = .Work_Limit
		return false
	}
	return true
}

// Queue the first root item at depth zero. A zero handle is no item.
walker_start :: proc(w: ^Walker, first: u64) {
	if first == 0 || !walker_charge(w, 1) {
		return
	}
	walker_push(w, first, 0)
}

@(private)
walker_push :: proc(w: ^Walker, handle: u64, depth: u16) {
	if _, err := append(&w.pending, Frame{handle, depth}); err != nil {
		walker_fail(w, .No_Memory)
	}
}

// One transition: pop a pending item, mark it, publish its row when eligible and queue its
// next sibling then its first child (so the child is visited first). Returns false when the
// walk is complete or has failed.
walker_step :: proc(w: ^Walker, src: Source) -> bool {
	if w.status != .Ok || len(w.pending) == 0 {
		return false
	}
	f := pop(&w.pending)
	if !walker_charge(w, NODE_COST) {
		return false
	}
	inserted, st := id_map_insert(&w.visited, f.handle, 0, false)
	if st != .Ok {
		walker_fail(w, st)
		return false
	}
	if !inserted {
		return true // repeated: ends this sibling chain only
	}
	node := src.load(src.data, w, f.handle)
	if w.status != .Ok {
		return false
	}
	if node.has_title {
		if !walker_charge(w, u64(len(node.title))) {
			return false
		}
		measured := title_measure(node.title)
		if measured.bytes > 0 {
			publish(w, src, f, node.title, measured)
			if w.status != .Ok {
				return false
			}
		}
	}
	if node.next != 0 {
		if !walker_charge(w, 1) {
			return false
		}
		walker_push(w, node.next, f.depth)
		if w.status != .Ok {
			return false
		}
	}
	if node.first != 0 {
		if !walker_charge(w, 1) {
			return false
		}
		if int(f.depth) + 1 <= w.limits.item_depth {
			walker_push(w, node.first, f.depth + 1)
			if w.status != .Ok {
				return false
			}
		}
	}
	return true
}

@(private)
publish :: proc(w: ^Walker, src: Source, f: Frame, raw: []u8, m: Title_Measure) {
	n := u64(m.bytes)
	if st := admit(w.totals, w.limits, n); st != .Ok {
		walker_fail(w, st)
		return
	}
	page, has_page := src.resolve(src.data, w, f.handle)
	if w.status != .Ok {
		return
	}
	buf, err := make([]u8, m.bytes, w.allocator)
	if err != nil {
		walker_fail(w, .No_Memory)
		return
	}
	title_fill(raw, m, buf)
	item := Item {
		title    = string(buf),
		depth    = f.depth,
		has_page = has_page,
		page     = page if has_page else 0,
	}
	if _, aerr := append(&w.items, item); aerr != nil {
		delete(buf, w.allocator)
		walker_fail(w, .No_Memory)
		return
	}
	w.totals = commit(w.totals, n)
}

// Run to completion. Returns the final status.
walker_run :: proc(w: ^Walker, src: Source) -> Status {
	for walker_step(w, src) {}
	return w.status
}

// Free every owned title and scratch structure (idempotent). Safe on a zero Walker.
walker_destroy :: proc(w: ^Walker) {
	for it in w.items {
		delete(it.title, w.allocator)
	}
	delete(w.items)
	delete(w.pending)
	id_map_destroy(&w.visited)
	w.items = nil
	w.pending = nil
	w.totals = {}
}

// Publish the result: exact-size items on Ok, nothing otherwise. Scratch is always released.
// The returned slice and titles belong to the walker allocator.
walker_finish :: proc(w: ^Walker) -> (items: []Item, status: Status) {
	if w.status == .Ok && len(w.items) > 0 {
		out, err := make([]Item, len(w.items), w.allocator)
		if err != nil {
			w.status = .No_Memory
		} else {
			copy(out, w.items[:])
			clear(&w.items) // titles now belong to out
			items = out
		}
	}
	walker_destroy(w)
	return items, w.status
}
