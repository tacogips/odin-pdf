#+test
package scalar_consumer

import "core:testing"
import scalar "../../scalar"

@(test)
empty_consumer_input :: proc(t: ^testing.T) {
 input: []u16
 for policy in ([?]scalar.Policy{.Strict, .Replace}) {
  for budget in ([?]u64{0, max(u64)}) {
   dst := [2]u8{0xcc, 0xcc}
   s, status := scalar.take_utf8(input, policy, budget, dst[1:1])
   testing.expect(t, status == .Complete && s.units == 0 && s.bytes == 0 && s.remaining == budget)
   testing.expect(t, dst[0] == 0xcc && dst[1] == 0xcc)
  }
 }
}

@(test)
scan_boundaries :: proc(t: ^testing.T) {
 units := [?]u16{'A', 0x65e5, 0xd840, 0xdc00, 0xd83d, 0xde00}
 offsets := [?]int{0, 1, 2, 4, 6}
 bytes := [?]int{0, 1, 4, 8, 12}
 values := [?]u32{'A', 0x65e5, 0x20000, 0x1f600}
 out: [14]u8
 for &b in out { b = 0xcc }
 s := scalar.State{remaining = 12}
 status: scalar.Step_Status
 for i in 0 ..< 4 {
  item := scalar.next(units[s.units:], .Strict)
  testing.expect(t, item.status == .Scalar && item.value == values[i] && item.units == offsets[i+1]-offsets[i] && item.width == bytes[i+1]-bytes[i])
  s, status = scalar.step_utf8(units[:], .Strict, out[1:13], s)
  testing.expect(t, status == .Advanced && s.units == offsets[i+1] && s.bytes == bytes[i+1] && s.remaining == u64(12-bytes[i+1]))
 }
 item := scalar.next(units[6:], .Strict)
 testing.expect(t, item.status == .End && item.units == 0 && item.width == 0 && item.value == 0)
 _, status = scalar.step_utf8(units[:], .Strict, out[1:13], s)
 testing.expect(t, status == .Complete && out[0] == 0xcc && out[13] == 0xcc)
 expected := [?]u8{0x41, 0xe6, 0x97, 0xa5, 0xf0, 0xa0, 0x80, 0x80, 0xf0, 0x9f, 0x98, 0x80}
 for i in 0 ..< 12 { testing.expect(t, out[i+1] == expected[i]) }
}

@(test)
capacity_budget_matrix :: proc(t: ^testing.T) {
 fixtures := [?]struct { units: [2]u16, count: int, bytes: [4]u8, width: int, policy: scalar.Policy }{
  {{0, 0}, 1, {0, 0, 0, 0}, 1, .Strict},
  {{0x7f, 0}, 1, {0x7f, 0, 0, 0}, 1, .Strict},
  {{0x80, 0}, 1, {0xc2, 0x80, 0, 0}, 2, .Strict},
  {{0x65e5, 0}, 1, {0xe6, 0x97, 0xa5, 0}, 3, .Strict},
  {{0xd800, 0xdc00}, 2, {0xf0, 0x90, 0x80, 0x80}, 4, .Strict},
  {{0xdbff, 0xdfff}, 2, {0xf4, 0x8f, 0xbf, 0xbf}, 4, .Strict},
  {{0xdc00, 0}, 1, {0xef, 0xbf, 0xbd, 0}, 3, .Replace},
 }
 for f in fixtures {
  for prefix in 0 ..= 1 {
   input: [3]u16
   if prefix == 1 { input[0] = 'A' }
   for i in 0 ..< f.count { input[prefix+i] = f.units[i] }
   total := prefix + f.width
   for capacity in 0 ..= total+1 {
    for budget_case in 0 ..= total+2 {
     budget := u64(budget_case)
     if budget_case == total+2 { budget = max(u64) }
     dst: [8]u8
     for &b in dst { b = 0xcc }
     s, status := scalar.take_utf8(input[:prefix+f.count], f.policy, budget, dst[1:1+capacity])
     written, used := 0, 0
     if prefix == 0 || (capacity >= 1 && budget >= 1) {
      written = prefix; used = prefix
      if capacity >= total && budget >= u64(total) { written = total; used = prefix+f.count }
     }
     testing.expect(t, s.units == used && s.bytes == written && s.remaining == budget-u64(written))
     testing.expect(t, status == (used == prefix+f.count ? scalar.Step_Status.Complete : scalar.Step_Status.Cut))
     for i in 0 ..< len(dst) {
      want: u8 = 0xcc
      if i > 0 && i <= written {
       if prefix == 1 && i == 1 { want = 0x41 } else { want = f.bytes[i-1-prefix] }
      }
      testing.expect(t, dst[i] == want)
     }
    }
   }
  }
 }
}

@(test)
malformed_policies :: proc(t: ^testing.T) {
 cases := [?]struct { units: [4]u16, count: int, replacement: [8]u8, size: int }{
  {{0xdc00, 0, 0, 0}, 1, {0xef, 0xbf, 0xbd, 0, 0, 0, 0, 0}, 3},
  {{0xd800, 0, 0, 0}, 1, {0xef, 0xbf, 0xbd, 0, 0, 0, 0, 0}, 3},
  {{0xd800, 'B', 0, 0}, 2, {0xef, 0xbf, 0xbd, 0x42, 0, 0, 0, 0}, 4},
  {{0xd800, 0xd800, 0xdc00, 0}, 3, {0xef, 0xbf, 0xbd, 0xf0, 0x90, 0x80, 0x80, 0}, 7},
  {{0xdc00, 0xdc00, 0, 0}, 2, {0xef, 0xbf, 0xbd, 0xef, 0xbf, 0xbd, 0, 0}, 6},
 }
 for c in cases {
  input: [5]u16
  input[0] = 'A'
  for i in 0 ..< c.count { input[i+1] = c.units[i] }
  item := scalar.next(input[1:1+c.count], .Strict)
  testing.expect(t, item.status == .Invalid && item.value == 0 && item.units == 0 && item.width == 0)
  item = scalar.next(input[1:1+c.count], .Replace)
  testing.expect(t, item.status == .Scalar && item.value == 0xfffd && item.units == 1 && item.width == 3)
  dst: [10]u8
  for &b in dst { b = 0xcc }
  s, status := scalar.take_utf8(input[:1+c.count], .Strict, 1, dst[1:2])
  testing.expect(t, status == .Invalid && s.units == 1 && s.bytes == 1 && s.remaining == 0 && dst[1] == 0x41 && dst[0] == 0xcc && dst[2] == 0xcc)
  for &b in dst { b = 0xcc }
  s, status = scalar.take_utf8(input[:1+c.count], .Replace, 8, dst[1:9])
  testing.expect(t, status == .Complete && s.units == 1+c.count && s.bytes == 1+c.size && dst[1] == 0x41)
  for i in 0 ..< c.size { testing.expect(t, dst[i+2] == c.replacement[i]) }
  testing.expect(t, dst[0] == 0xcc && dst[9] == 0xcc)
 }
}
