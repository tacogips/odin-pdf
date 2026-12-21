#+build darwin
package pdf

// Native catalog access for the read-only outline. Only CoreGraphics catalog objects of the
// already open document are read: /Outlines, /Dests and /Names /Dests. Objects returned by the
// Get rule are borrowed and used only inside one call; nothing is retained, released or
// reopened. No content stream, URL, file or action is executed or dereferenced. Ordering,
// admission, work limits and rollback live in the portable outline_policy package.

import "base:runtime"
import "core:mem"
import NS "core:sys/darwin/Foundation"
import policy "outline_policy"

foreign import outline_frameworks {
	"system:CoreFoundation.framework",
	"system:CoreGraphics.framework",
}

// CGPDFObjectType.
@(private = "file")
OBJ_NAME :: i32(5)
@(private = "file")
OBJ_STRING :: i32(6)
@(private = "file")
OBJ_ARRAY :: i32(7)
@(private = "file")
OBJ_DICTIONARY :: i32(8)

@(private = "file")
Dict_Apply :: #type proc "c" (key: cstring, value: Rawref, info: rawptr)

@(default_calling_convention = "c")
foreign outline_frameworks {
	CGPDFDocumentGetCatalog :: proc(doc: Rawref) -> Rawref ---
	CGPDFPageGetDictionary :: proc(pdf_page: Rawref) -> Rawref ---
	CGPDFDictionaryGetCount :: proc(dict: Rawref) -> uint ---
	CGPDFDictionaryGetObject :: proc(dict: Rawref, key: cstring, value: ^Rawref) -> bool ---
	CGPDFDictionaryGetDictionary :: proc(dict: Rawref, key: cstring, value: ^Rawref) -> bool ---
	CGPDFDictionaryGetArray :: proc(dict: Rawref, key: cstring, value: ^Rawref) -> bool ---
	CGPDFDictionaryGetString :: proc(dict: Rawref, key: cstring, value: ^Rawref) -> bool ---
	CGPDFDictionaryGetName :: proc(dict: Rawref, key: cstring, value: ^cstring) -> bool ---
	CGPDFDictionaryApplyFunction :: proc(dict: Rawref, function: Dict_Apply, info: rawptr) ---
	CGPDFArrayGetCount :: proc(array: Rawref) -> uint ---
	CGPDFArrayGetObject :: proc(array: Rawref, index: uint, value: ^Rawref) -> bool ---
	CGPDFArrayGetDictionary :: proc(array: Rawref, index: uint, value: ^Rawref) -> bool ---
	CGPDFArrayGetString :: proc(array: Rawref, index: uint, value: ^Rawref) -> bool ---
	CGPDFObjectGetType :: proc(obj: Rawref) -> i32 ---
	CGPDFObjectGetValue :: proc(obj: Rawref, type: i32, value: rawptr) -> bool ---
	CGPDFStringGetLength :: proc(s: Rawref) -> uint ---
	CGPDFStringGetBytePtr :: proc(s: Rawref) -> [^]u8 ---
}

@(private = "file")
Native :: struct {
	ctx:   runtime.Context,
	w:     ^policy.Walker,
	pages: policy.Id_Map, // page dictionary identity -> one-based page, first page wins
	seen:  policy.Id_Map, // visited name-tree nodes
	names: policy.Name_Table,
}

@(private = "file")
spend :: proc(n: ^Native, units: u64) -> bool {
	return policy.walker_charge(n.w, units)
}

@(private = "file")
alive :: proc(n: ^Native) -> bool {
	return n.w.status == .Ok
}

@(private = "file")
id_of :: proc(ref: Rawref) -> u64 {
	return u64(uintptr(ref))
}

@(private = "file")
string_bytes :: proc(s: Rawref) -> []u8 {
	size := CGPDFStringGetLength(s)
	if size == 0 {
		return nil
	}
	ptr := CGPDFStringGetBytePtr(s)
	if ptr == nil {
		return nil
	}
	return ptr[:size]
}

// Bounded scan of a NUL-terminated name: every byte is debited before it is read.
@(private = "file")
name_bytes :: proc(n: ^Native, c: cstring) -> (bytes: []u8, ok: bool) {
	if c == nil {
		return nil, false
	}
	p := cast([^]u8)rawptr(c)
	size := 0
	for p[size] != 0 {
		if !spend(n, 1) {
			return nil, false
		}
		size += 1
	}
	return p[:size], true
}

@(private = "file")
dict_dict :: proc(n: ^Native, d: Rawref, key: cstring) -> Rawref {
	if d == nil || !spend(n, 1) {
		return nil
	}
	out: Rawref
	if CGPDFDictionaryGetDictionary(d, key, &out) {
		return out
	}
	return nil
}

@(private = "file")
dict_array :: proc(n: ^Native, d: Rawref, key: cstring) -> Rawref {
	if d == nil || !spend(n, 1) {
		return nil
	}
	out: Rawref
	if CGPDFDictionaryGetArray(d, key, &out) {
		return out
	}
	return nil
}

@(private = "file")
dict_string :: proc(n: ^Native, d: Rawref, key: cstring) -> Rawref {
	if d == nil || !spend(n, 1) {
		return nil
	}
	out: Rawref
	if CGPDFDictionaryGetString(d, key, &out) {
		return out
	}
	return nil
}

@(private = "file")
dict_object :: proc(n: ^Native, d: Rawref, key: cstring) -> (Rawref, bool) {
	if d == nil || !spend(n, 1) {
		return nil, false
	}
	out: Rawref
	if CGPDFDictionaryGetObject(d, key, &out) {
		return out, true
	}
	return nil, false
}

@(private = "file")
lookup_name :: proc(n: ^Native, key: []u8) -> (page: u32, ok: bool) {
	if !spend(n, 1) {
		return 0, false
	}
	return policy.name_get(&n.names, key)
}

@(private = "file")
bind_name :: proc(n: ^Native, key: []u8, page: u32) {
	if !spend(n, 1) {
		return
	}
	if st := policy.name_set(&n.names, key, page); st != .Ok {
		policy.walker_fail(n.w, st)
	}
}

// One-based page of a destination array: only element zero, matched by dictionary identity
// against the document's actual pages. View and coordinate operands are never read.
@(private = "file")
array_page :: proc(n: ^Native, arr: Rawref) -> (page: u32, ok: bool) {
	if !spend(n, 1) || CGPDFArrayGetCount(arr) == 0 {
		return 0, false
	}
	d: Rawref
	if !CGPDFArrayGetDictionary(arr, 0, &d) || !spend(n, 1) {
		return 0, false
	}
	return policy.id_map_get(&n.pages, id_of(d))
}

// Value of a named destination: an array, or a dictionary wrapping an array in /D.
@(private = "file")
value_page :: proc(n: ^Native, obj: Rawref) -> (page: u32, ok: bool) {
	switch CGPDFObjectGetType(obj) {
	case OBJ_ARRAY:
		arr: Rawref
		if CGPDFObjectGetValue(obj, OBJ_ARRAY, &arr) {
			return array_page(n, arr)
		}
	case OBJ_DICTIONARY:
		d: Rawref
		if CGPDFObjectGetValue(obj, OBJ_DICTIONARY, &d) {
			if arr := dict_array(n, d, "D"); arr != nil {
				return array_page(n, arr)
			}
		}
	}
	return 0, false
}

// Resolve a /Dest or /D operand. `recognized` is true for an array, name or string even
// when it does not resolve.
@(private = "file")
resolve_operand :: proc(n: ^Native, obj: Rawref) -> (page: u32, found: bool, recognized: bool) {
	switch CGPDFObjectGetType(obj) {
	case OBJ_ARRAY:
		arr: Rawref
		if CGPDFObjectGetValue(obj, OBJ_ARRAY, &arr) {
			page, found = array_page(n, arr)
			return page, found, true
		}
	case OBJ_NAME:
		name: cstring
		if CGPDFObjectGetValue(obj, OBJ_NAME, &name) {
			if key, ok := name_bytes(n, name); ok {
				page, found = lookup_name(n, key)
			}
			return page, found, true
		}
	case OBJ_STRING:
		s: Rawref
		if CGPDFObjectGetValue(obj, OBJ_STRING, &s) {
			key := string_bytes(s)
			if spend(n, u64(len(key))) {
				page, found = lookup_name(n, key)
			}
			return page, found, true
		}
	}
	return 0, false, false
}

@(private = "file")
dests_apply :: proc "c" (key: cstring, value: Rawref, info: rawptr) {
	n := cast(^Native)info
	context = n.ctx
	if !alive(n) {
		return
	}
	kb, ok := name_bytes(n, key)
	if !ok {
		return
	}
	if page, found := value_page(n, value); found && alive(n) {
		bind_name(n, kb, page)
	}
}

// Legacy /Dests dictionary. The entry count is debited before the non-stoppable enumeration.
@(private = "file")
collect_dests_dict :: proc(n: ^Native, d: Rawref) {
	if !spend(n, u64(CGPDFDictionaryGetCount(d))) {
		return
	}
	CGPDFDictionaryApplyFunction(d, dests_apply, n)
}

@(private = "file")
collect_name_tree :: proc(n: ^Native, node: Rawref, depth: int) {
	if !alive(n) || depth > n.w.limits.name_depth || !spend(n, policy.NODE_COST) {
		return
	}
	inserted, st := policy.id_map_insert(&n.seen, id_of(node), 0, false)
	if st != .Ok {
		policy.walker_fail(n.w, st)
		return
	}
	if !inserted {
		return // a repeated node skips its subtree
	}
	if names := dict_array(n, node, "Names"); names != nil {
		count := CGPDFArrayGetCount(names)
		i := uint(0)
		PAIR_SLOTS :: 2 // One key and one destination per name-tree entry.
		for i + 1 < count && alive(n) {
			if !spend(n, PAIR_SLOTS) {
				return
			}
			key, value: Rawref
			if CGPDFArrayGetString(names, i, &key) && CGPDFArrayGetObject(names, i + 1, &value) {
				kb := string_bytes(key)
				if !spend(n, u64(len(kb))) {
					return
				}
				if page, found := value_page(n, value); found && alive(n) {
					bind_name(n, kb, page)
				}
			}
			i += PAIR_SLOTS
		}
	}
	if kids := dict_array(n, node, "Kids"); kids != nil {
		count := CGPDFArrayGetCount(kids)
		for i in 0 ..< count {
			if !alive(n) || !spend(n, 1) {
				return
			}
			kid: Rawref
			if CGPDFArrayGetDictionary(kids, i, &kid) {
				collect_name_tree(n, kid, depth + 1)
			}
		}
	}
}

@(private = "file")
native_load :: proc(data: rawptr, _: ^policy.Walker, handle: u64) -> policy.Node {
	n := cast(^Native)data
	item := Rawref(uintptr(handle))
	node: policy.Node
	if t := dict_string(n, item, "Title"); t != nil {
		node.has_title = true
		node.title = string_bytes(t)
	}
	if c := dict_dict(n, item, "First"); c != nil {
		node.first = id_of(c)
	}
	if x := dict_dict(n, item, "Next"); x != nil {
		node.next = id_of(x)
	}
	return node
}

// An unresolved recognized /Dest takes precedence over /A. Otherwise only an exact /GoTo
// action's /D counts. Remote, file, URL and chained actions are never followed.
@(private = "file")
native_resolve :: proc(data: rawptr, _: ^policy.Walker, handle: u64) -> (page: u32, ok: bool) {
	n := cast(^Native)data
	item := Rawref(uintptr(handle))
	if obj, present := dict_object(n, item, "Dest"); present {
		pg, found, recognized := resolve_operand(n, obj)
		if recognized {
			return pg, found
		}
	}
	action := dict_dict(n, item, "A")
	if action == nil || !spend(n, 1) {
		return 0, false
	}
	kind: cstring
	if !CGPDFDictionaryGetName(action, "S", &kind) {
		return 0, false
	}
	kb, scanned := name_bytes(n, kind)
	if !scanned || string(kb) != "GoTo" {
		return 0, false
	}
	if obj, present := dict_object(n, action, "D"); present {
		pg, found, _ := resolve_operand(n, obj)
		return pg, found
	}
	return 0, false
}

// Records each page dictionary identity with its one-based page number.
@(private = "file")
index_pages :: proc(n: ^Native, doc: Document) {
	if doc.count > u64(max(u32)) {
		policy.walker_fail(n.w, .Overflow)
	}
	for index := u64(1); index <= doc.count && alive(n); index += 1 {
		if !spend(n, 1) {
			break
		}
		pg := CGPDFDocumentGetPage(doc.cg, uint(index))
		if pg == nil {
			continue
		}
		d := CGPDFPageGetDictionary(pg)
		if d == nil || !spend(n, 1) {
			continue
		}
		if _, st := policy.id_map_insert(&n.pages, id_of(d), u32(index), false); st != .Ok {
			policy.walker_fail(n.w, st)
		}
	}
}

// Binds destination names from the legacy /Dests dictionary, then the /Names /Dests tree.
@(private = "file")
index_named_dests :: proc(n: ^Native, catalog: Rawref) {
	if alive(n) {
		if dests := dict_dict(n, catalog, "Dests"); dests != nil {
			collect_dests_dict(n, dests)
		}
	}
	if alive(n) {
		if names := dict_dict(n, catalog, "Names"); names != nil {
			if tree := dict_dict(n, names, "Dests"); tree != nil {
				collect_name_tree(n, tree, 0)
			}
		}
	}
}

// Read-only outline of an open document. `work` reports the units debited, for tests that
// pin limit boundaries. The result owns its rows and titles on Ok and is empty otherwise.
@(private)
backend_outline :: proc(doc: Document, limits: policy.Limits, a: mem.Allocator) -> (result: Outline_Result, work: u64) {
	NS.scoped_autoreleasepool()
	result.allocator = a
	if doc.cg == nil {
		result.status = .Invalid
		return
	}
	w: policy.Walker
	policy.walker_init(&w, limits, a)
	n := Native {
		ctx = context,
		w   = &w,
	}
	policy.id_map_init(&n.pages, a)
	policy.id_map_init(&n.seen, a)
	policy.name_table_init(&n.names, a)

	catalog := CGPDFDocumentGetCatalog(doc.cg)
	first: Rawref
	if catalog != nil {
		if outlines := dict_dict(&n, catalog, "Outlines"); outlines != nil {
			first = dict_dict(&n, outlines, "First")
		}
	}
	// Page and name indexing are skipped when there is no first item.
	if alive(&n) && first != nil {
		index_pages(&n, doc)
		index_named_dests(&n, catalog)
		if alive(&n) {
			policy.walker_start(&w, id_of(first))
		}
		if alive(&n) {
			src := policy.Source {
				data    = &n,
				load    = native_load,
				resolve = native_resolve,
			}
			policy.walker_run(&w, src)
		}
	}
	work = w.work
	policy.id_map_destroy(&n.pages)
	policy.id_map_destroy(&n.seen)
	policy.name_table_destroy(&n.names)
	result.items, result.status = policy.walker_finish(&w)
	return
}
