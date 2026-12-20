package scalar

Policy :: enum { Strict, Replace }
Next_Status :: enum { Scalar, End, Invalid }
Scalar :: struct { value: u32, units, width: int, status: Next_Status }
State :: struct { units, bytes: int, remaining: u64 }
Step_Status :: enum { Advanced, Complete, Cut, Invalid }

// Slices must remain disjoint; resume only with state returned for the same slices.
next :: proc "contextless" (units: []u16, policy: Policy) -> Scalar {
 if len(units) == 0 { return {status = .End} }
 u := u32(units[0])
 v := u
 count := 1
 if u >= 0xd800 && u <= 0xdbff && len(units) > 1 && units[1] >= 0xdc00 && units[1] <= 0xdfff {
  v = 0x10000 + ((u - 0xd800) << 10) + (u32(units[1]) - 0xdc00)
  count = 2
 } else if u >= 0xd800 && u <= 0xdfff {
  if policy == .Strict { return {status = .Invalid} }
  v = 0xfffd
 }
 w := 1
 if v >= 0x10000 { w = 4 } else if v >= 0x800 { w = 3 } else if v >= 0x80 { w = 2 }
 return {value = v, units = count, width = w, status = .Scalar}
}

step_utf8 :: proc "contextless" (units: []u16, policy: Policy, dst: []u8, state: State) -> (State, Step_Status) {
 s := state
 item := next(units[s.units:], policy)
 if item.status == .End { return s, .Complete }
 if item.status == .Invalid { return s, .Invalid }
 w, v, n := item.width, item.value, s.bytes
 if w > len(dst) - n || u64(w) > s.remaining { return s, .Cut }
 switch w {
 case 1: dst[n] = u8(v)
 case 2:
  dst[n] = u8(0xc0 | (v >> 6)); dst[n+1] = u8(0x80 | (v & 0x3f))
 case 3:
  dst[n] = u8(0xe0 | (v >> 12)); dst[n+1] = u8(0x80 | ((v >> 6) & 0x3f)); dst[n+2] = u8(0x80 | (v & 0x3f))
 case 4:
  dst[n] = u8(0xf0 | (v >> 18)); dst[n+1] = u8(0x80 | ((v >> 12) & 0x3f)); dst[n+2] = u8(0x80 | ((v >> 6) & 0x3f)); dst[n+3] = u8(0x80 | (v & 0x3f))
 }
 s.units += item.units
 s.bytes += w
 s.remaining -= u64(w)
 return s, .Advanced
}

take_utf8 :: proc "contextless" (units: []u16, policy: Policy, budget: u64, dst: []u8) -> (State, Step_Status) {
 s := State{remaining = budget}
 for {
  next_state, status := step_utf8(units, policy, dst, s)
  s = next_state
  if status != .Advanced { return s, status }
 }
}
