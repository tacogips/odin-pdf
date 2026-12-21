package outline_policy

import "base:runtime"

// Allocation-fallible open-addressing tables. Table operations cost a fixed amount charged
// by the caller (key length plus one for names), never by probe count, so work totals do not
// depend on pointer layout. Load stays at or below one half, so probing always terminates.

// Keep capacities powers of two so that probing can wrap with a bit mask.
@(private)
next_capacity :: proc(current: int) -> (capacity: int, status: Status) {
	INITIAL_CAPACITY :: 16
	if current > max(int) / 4 {
		return 0, .Overflow
	}
	return max(INITIAL_CAPACITY, current * 2), .Ok
}

Id_Map :: struct {
	allocator: runtime.Allocator,
	keys:      []u64, // zero marks an empty slot; zero is never a valid identity
	vals:      []u32,
	count:     int,
}

id_map_init :: proc(m: ^Id_Map, a: runtime.Allocator) {
	m^ = {}
	m.allocator = a
}

id_map_destroy :: proc(m: ^Id_Map) {
	if m.keys != nil {
		delete(m.keys, m.allocator)
		delete(m.vals, m.allocator)
	}
	a := m.allocator
	m^ = {}
	m.allocator = a
}

@(private)
id_hash :: proc "contextless" (k: u64) -> u64 {
	x := k
	x ~= x >> 33
	x *= 0xff51afd7ed558ccd
	x ~= x >> 33
	return x
}

@(private)
id_map_grow :: proc(m: ^Id_Map) -> Status {
	new_cap, status := next_capacity(len(m.keys))
	if status != .Ok {return status}
	keys, kerr := make([]u64, new_cap, m.allocator)
	if kerr != nil {
		return .No_Memory
	}
	vals, verr := make([]u32, new_cap, m.allocator)
	if verr != nil {
		delete(keys, m.allocator)
		return .No_Memory
	}
	mask := u64(new_cap - 1)
	for old, i in m.keys {
		if old == 0 {continue}
		at := id_hash(old) & mask
		for keys[at] != 0 {
			at = (at + 1) & mask
		}
		keys[at] = old
		vals[at] = m.vals[i]
	}
	if m.keys != nil {
		delete(m.keys, m.allocator)
		delete(m.vals, m.allocator)
	}
	m.keys = keys
	m.vals = vals
	return .Ok
}

// Insert a nonzero key. `inserted` is false when present; its value is replaced only with
// `overwrite`.
id_map_insert :: proc(m: ^Id_Map, key: u64, val: u32, overwrite: bool) -> (inserted: bool, st: Status) {
	if key == 0 {
		return false, .Invalid
	}
	if (m.count + 1) * 2 > len(m.keys) {
		if s := id_map_grow(m); s != .Ok {
			return false, s
		}
	}
	mask := u64(len(m.keys) - 1)
	at := id_hash(key) & mask
	for m.keys[at] != 0 {
		if m.keys[at] == key {
			if overwrite {
				m.vals[at] = val
			}
			return false, .Ok
		}
		at = (at + 1) & mask
	}
	m.keys[at] = key
	m.vals[at] = val
	m.count += 1
	return true, .Ok
}

id_map_get :: proc(m: ^Id_Map, key: u64) -> (val: u32, ok: bool) {
	if len(m.keys) == 0 || key == 0 {
		return 0, false
	}
	mask := u64(len(m.keys) - 1)
	at := id_hash(key) & mask
	for m.keys[at] != 0 {
		if m.keys[at] == key {
			return m.vals[at], true
		}
		at = (at + 1) & mask
	}
	return 0, false
}

// ---------------------------------------------------------------------------------------
// Destination names: exact byte keys (length and every byte, NUL included).

Name_Entry :: struct {
	key:  []u8, // owned; nil for the empty key
	hash: u64,
	page: u32,
}

Name_Table :: struct {
	allocator: runtime.Allocator,
	entries:   [dynamic]Name_Entry,
	slots:     []int, // entry index plus one; zero is empty
}

name_table_init :: proc(t: ^Name_Table, a: runtime.Allocator) {
	t^ = {}
	t.allocator = a
	t.entries = make([dynamic]Name_Entry, 0, 0, a)
}

name_table_destroy :: proc(t: ^Name_Table) {
	for e in t.entries {
		if e.key != nil {
			delete(e.key, t.allocator)
		}
	}
	delete(t.entries)
	if t.slots != nil {
		delete(t.slots, t.allocator)
	}
	a := t.allocator
	t^ = {}
	t.allocator = a
}

@(private)
name_hash :: proc "contextless" (key: []u8) -> u64 {
	h := u64(0xcbf29ce484222325)
	for b in key {
		h ~= u64(b)
		h *= 0x100000001b3
	}
	return h
}

@(private)
name_equal :: proc "contextless" (e: Name_Entry, hash: u64, key: []u8) -> bool {
	if e.hash != hash || len(e.key) != len(key) {
		return false
	}
	for i in 0 ..< len(key) {
		if e.key[i] != key[i] {
			return false
		}
	}
	return true
}

@(private)
name_rebuild :: proc(t: ^Name_Table) -> Status {
	new_cap, status := next_capacity(len(t.slots))
	if status != .Ok {return status}
	slots, err := make([]int, new_cap, t.allocator)
	if err != nil {
		return .No_Memory
	}
	mask := u64(new_cap - 1)
	for e, i in t.entries {
		at := e.hash & mask
		for slots[at] != 0 {
			at = (at + 1) & mask
		}
		slots[at] = i + 1
	}
	if t.slots != nil {
		delete(t.slots, t.allocator)
	}
	t.slots = slots
	return .Ok
}

name_get :: proc(t: ^Name_Table, key: []u8) -> (page: u32, ok: bool) {
	if len(t.slots) == 0 {
		return 0, false
	}
	hash := name_hash(key)
	mask := u64(len(t.slots) - 1)
	at := hash & mask
	for t.slots[at] != 0 {
		e := t.entries[t.slots[at] - 1]
		if name_equal(e, hash, key) {
			return e.page, true
		}
		at = (at + 1) & mask
	}
	return 0, false
}

// Insert or replace (last binding wins). The key is copied.
name_set :: proc(t: ^Name_Table, key: []u8, page: u32) -> Status {
	if (len(t.entries) + 1) * 2 > len(t.slots) {
		if s := name_rebuild(t); s != .Ok {
			return s
		}
	}
	hash := name_hash(key)
	mask := u64(len(t.slots) - 1)
	at := hash & mask
	for t.slots[at] != 0 {
		idx := t.slots[at] - 1
		if name_equal(t.entries[idx], hash, key) {
			t.entries[idx].page = page
			return .Ok
		}
		at = (at + 1) & mask
	}
	owned: []u8
	if len(key) > 0 {
		k, err := make([]u8, len(key), t.allocator)
		if err != nil {
			return .No_Memory
		}
		copy(k, key)
		owned = k
	}
	if _, err := append(&t.entries, Name_Entry{key = owned, hash = hash, page = page}); err != nil {
		if owned != nil {
			delete(owned, t.allocator)
		}
		return .No_Memory
	}
	t.slots[at] = len(t.entries)
	return .Ok
}
