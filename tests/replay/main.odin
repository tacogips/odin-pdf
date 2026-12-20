package main

import "core:fmt"
import "core:os"
import scalar "../../scalar"
import q "../../vendor/raven/quint-odin"

field :: proc(r: q.Record, name: string) -> (q.Value, bool) { return q.record_get(r, name) }
number :: proc(r: q.Record, name: string, $T: typeid) -> (T, bool) {
 v, ok := field(r, name); if !ok { return 0, false }
 n, err := q.expect_int(v, T); return n, err == nil
}
str :: proc(r: q.Record, name: string) -> (string, bool) {
 v, ok := field(r, name); if !ok { return "", false }
 s, err := q.expect_string(v); return s, err == nil
}
bytes :: proc(r: q.Record, name: string, out: []u8) -> bool {
 v, ok := field(r, name); if !ok { return false }
 m, err := q.expect_map(v); if err != nil || len(m) != len(out) { return false }
 seen := make([]bool, len(out)); defer delete(seen)
 for e in m {
  i, ie := q.expect_int(e.key, int); b, be := q.expect_int(e.value, u8)
  if ie != nil || be != nil || i < 0 || i >= len(out) || seen[i] { return false }
  seen[i] = true; out[i] = b
 }
 return true
}
replay :: proc(path: string) -> bool {
 tr: q.Trace
 err, ioerr := q.read_trace(&tr, path, context.allocator)
 if ioerr != nil || err != nil { fmt.eprintfln("%s: read/parse error: %v %v", path, ioerr, err); return false }
 defer q.destroy_trace(&tr)
 if len(tr.states) == 0 { fmt.eprintfln("%s: missing states", path); return false }
 init, ok := tr.states[0].(q.Record); if !ok { return false }
 uv, found := field(init, "units"); if !found { fmt.eprintfln("%s: missing units", path); return false }
 list, le := q.expect_list(uv); if le != nil { return false }
 units := make([]u16, len(list)); defer delete(units)
 for v, i in list { n, e := q.expect_int(v, u16); if e != nil { return false }; units[i] = n }
 p, pok := str(init, "policy"); cap, cok := number(init, "capacity", int); budget, bok := number(init, "initial_budget", u64)
 if !pok || !cok || !bok || cap < 0 || cap > 6 || (p != "Strict" && p != "Replace") { fmt.eprintfln("%s: invalid inputs", path); return false }
 policy := scalar.Policy.Strict; if p == "Replace" { policy = .Replace }
 initial: [6]u8; if !bytes(init, "initial_dst", initial[:]) { fmt.eprintfln("%s: invalid initial destination", path); return false }
 dst := initial
 state := scalar.State{remaining = budget}; status := "Ready"
 for value, i in tr.states {
  row, rowok := value.(q.Record); if !rowok { return false }
  names := []string{"units", "policy", "capacity", "initial_budget", "initial_dst"}
  for name in names {
   a, aok := field(init, name); b, bfound := field(row, name)
   if !aok || !bfound || !q.value_equal(a, b) { fmt.eprintfln("%s step %d: invalid input %s", path, i, name); return false }
  }
  op, opok := str(row, "op")
  if !opok || (i == 0 && op != "init") || (i > 0 && (op != "step" || (status != "Ready" && status != "Advanced"))) { fmt.eprintfln("%s step %d: invalid action", path, i); return false }
  if i > 0 {
   next, result := scalar.step_utf8(units, policy, dst[:cap], state)
   state = next
   switch result { case .Advanced: status = "Advanced"; case .Complete: status = "Complete"; case .Cut: status = "Cut"; case .Invalid: status = "Invalid" }
  }
  eu, uok := number(row, "unit_cursor", int); eb, eok := number(row, "byte_cursor", int); er, rok := number(row, "budget", u64); es, sok := str(row, "status")
  expected: [6]u8; dok := bytes(row, "dst", expected[:])
  if !uok || !eok || !rok || !sok || !dok { fmt.eprintfln("%s step %d: malformed state", path, i); return false }
  if state.units != eu || state.bytes != eb || state.remaining != er || status != es || dst != expected {
   fmt.eprintfln("%s step %d: state mismatch: expected %v %v %v %s %v actual %v %v %v %s %v", path, i, eu, eb, er, es, expected, state.units, state.bytes, state.remaining, status, dst); return false
  }
  if status != "Ready" && status != "Advanced" {
   whole := initial
   ws, wt := scalar.take_utf8(units, policy, budget, whole[:cap])
   if ws != state || fmt.tprintf("%v", wt) != status || whole != expected { fmt.eprintfln("%s step %d: whole-prefix mismatch: expected %v %s %v actual %v %v %v", path, i, state, status, expected, ws, wt, whole); return false }
  }
 }
 return true
}
main :: proc() {
 if len(os.args) < 2 { fmt.eprintln("usage: replay TRACE..."); os.exit(2) }
 for path in os.args[1:] { if !replay(path) { os.exit(1) } }
}
