#+test
package scalar

import "core:testing"

@(test)
prefix_and_surrogates :: proc(t: ^testing.T) {
 units := [?]u16{'A', 0x65e5, 0xd840, 0xdc00, 0xd83d, 0xde00}
 expected := [?]u8{0x41, 0xe6, 0x97, 0xa5, 0xf0, 0xa0, 0x80, 0x80, 0xf0, 0x9f, 0x98, 0x80}
 for room in 0 ..= 12 {
  dst: [14]u8
  for &b in dst { b = 0xcc }
  state, status := take_utf8(units[:], .Strict, u64(room), dst[1:13])
  testing.expect(t, state.bytes <= room && dst[0] == 0xcc && dst[13] == 0xcc)
  for i in 0 ..< state.bytes { testing.expect(t, dst[i+1] == expected[i]) }
  for i in state.bytes ..< 12 { testing.expect(t, dst[i+1] == 0xcc) }
  testing.expect(t, status == (room == 12 ? Step_Status.Complete : Step_Status.Cut))
 }
 malformed := [?]u16{'A', 0xd800, 'B'}
 dst: [8]u8
 state, status := take_utf8(malformed[:], .Strict, 8, dst[:])
 testing.expect(t, status == .Invalid && state.units == 1 && state.bytes == 1)
 state, status = take_utf8(malformed[:], .Replace, 8, dst[:])
 testing.expect(t, status == .Complete && state.units == 3 && state.bytes == 5)
 testing.expect(t, dst[1] == 0xef && dst[2] == 0xbf && dst[3] == 0xbd)
}

@(test)
consumer_capacity_matrix :: proc(t: ^testing.T) {
 // Each fixture begins with ASCII, as in a CLI writing a bounded prefix.
 fixtures := [?]struct { units: [3]u16, count: int, bytes: [5]u8, width: int }{
  {{'A', 0x7f, 0}, 2, {0x41, 0x7f, 0, 0, 0}, 1},
  {{'A', 0x80, 0}, 2, {0x41, 0xc2, 0x80, 0, 0}, 2},
  {{'A', 0x65e5, 0}, 2, {0x41, 0xe6, 0x97, 0xa5, 0}, 3},
  {{'A', 0xd840, 0xdc00}, 3, {0x41, 0xf0, 0xa0, 0x80, 0x80}, 4},
  {{'A', 0xdc00, 0}, 2, {0x41, 0xef, 0xbf, 0xbd, 0}, 3},
 }
 for &fixture in fixtures {
  for capacity in 0 ..= 6 {
   for budget in 0 ..= 6 {
    dst: [8]u8
    for &b in dst { b = 0xcc }
    state, status := take_utf8(fixture.units[:fixture.count], .Replace, u64(budget), dst[1:1+capacity])
    written := 0
    used := 0
    if capacity >= 1 && budget >= 1 {
     written = 1; used = 1
     if capacity >= 1+fixture.width && budget >= 1+fixture.width {
      written += fixture.width; used = fixture.count
     }
    }
    testing.expect(t, state.bytes == written && state.units == used && state.remaining == u64(budget-written))
    testing.expect(t, status == (used == fixture.count ? Step_Status.Complete : Step_Status.Cut))
    for i in 0 ..< written { testing.expect(t, dst[i+1] == fixture.bytes[i]) }
    for i in written+1 ..< len(dst) { testing.expect(t, dst[i] == 0xcc) }
    testing.expect(t, dst[0] == 0xcc)
   }
  }
 }
}

@(test)
strict_boundaries_and_invalid :: proc(t: ^testing.T) {
 empty: []u16
 dst := [4]u8{0xcc, 0xcc, 0xcc, 0xcc}
 state, status := take_utf8(empty, .Strict, 0, dst[:])
 testing.expect(t, status == .Complete && state.units == 0 && state.bytes == 0)
 for unit in ([?]u16{0xd800, 0xdc00}) {
  input := [1]u16{unit}
  state, status = take_utf8(input[:], .Strict, 0, dst[:])
  testing.expect(t, status == .Invalid && state.units == 0 && state.bytes == 0 && dst[0] == 0xcc)
  state, status = take_utf8(input[:], .Replace, max(u64), dst[:2])
  testing.expect(t, status == .Cut && state.units == 0 && state.bytes == 0 && dst[0] == 0xcc)
  state, status = take_utf8(input[:], .Replace, max(u64), dst[:3])
  testing.expect(t, status == .Complete && state.units == 1 && state.bytes == 3)
  testing.expect(t, dst[0] == 0xef && dst[1] == 0xbf && dst[2] == 0xbd && dst[3] == 0xcc)
  dst = {0xcc, 0xcc, 0xcc, 0xcc}
 }
 pair := [?]u16{0xdbff, 0xdfff}
 item := next(pair[:], .Strict)
 testing.expect(t, item.status == .Scalar && item.value == 0x10ffff && item.units == 2 && item.width == 4)
}

@(test)
resume_across_malformed_and_pair :: proc(t: ^testing.T) {
 // A low surrogate followed by a valid pair and an unmatched high surrogate.
 units := [?]u16{0xdc00, 0xd83d, 0xde00, 0xd800}
 expected := [?]u8{0xef, 0xbf, 0xbd, 0xf0, 0x9f, 0x98, 0x80, 0xef, 0xbf, 0xbd}
 dst := [12]u8{0xcc, 0xcc, 0xcc, 0xcc, 0xcc, 0xcc, 0xcc, 0xcc, 0xcc, 0xcc, 0xcc, 0xcc}
 s := State{remaining = 10}
 status: Step_Status
 s, status = step_utf8(units[:], .Replace, dst[1:11], s)
 testing.expect(t, status == .Advanced && s.units == 1 && s.bytes == 3 && s.remaining == 7)
 s, status = step_utf8(units[:], .Replace, dst[1:11], s)
 testing.expect(t, status == .Advanced && s.units == 3 && s.bytes == 7 && s.remaining == 3)
 s, status = step_utf8(units[:], .Replace, dst[1:11], s)
 testing.expect(t, status == .Advanced && s.units == 4 && s.bytes == 10 && s.remaining == 0)
 s, status = step_utf8(units[:], .Replace, dst[1:11], s)
 testing.expect(t, status == .Complete && s.units == 4 && s.bytes == 10)
 for i in 0 ..< len(expected) { testing.expect(t, dst[i+1] == expected[i]) }
 testing.expect(t, dst[0] == 0xcc && dst[11] == 0xcc)
}
