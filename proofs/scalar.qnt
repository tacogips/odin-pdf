module scalar {
  // Inputs are retained in every state so an ITF initialization is replayable.
  var units: List[int]
  var policy: str
  var capacity: int
  var initial_budget: int
  var initial_dst: int -> int
  var dst: int -> int
  var unit_cursor: int
  var byte_cursor: int
  var budget: int
  var status: str
  var op: str

  pure def high(u: int): bool = u >= 55296 and u <= 56319
  pure def low(u: int): bool = u >= 56320 and u <= 57343
  val at_end = unit_cursor >= units.length()
  val first = if (at_end) 0 else units[unit_cursor]
  val pair = if (at_end or unit_cursor + 1 >= units.length()) false
             else high(first) and low(units[unit_cursor + 1])
  val broken = (high(first) or low(first)) and not(pair)
  val codepoint = if (pair) 65536 + (first - 55296) * 1024 + (units[unit_cursor + 1] - 56320)
                  else if (broken) 65533 else first
  val width = if (codepoint < 128) 1 else if (codepoint < 2048) 2 else if (codepoint < 65536) 3 else 4
  val b0 = if (width == 1) codepoint else if (width == 2) 192 + codepoint / 64 else if (width == 3) 224 + codepoint / 4096 else 240 + codepoint / 262144
  val b1 = if (width == 2) 128 + codepoint % 64 else if (width == 3) 128 + (codepoint / 64) % 64 else 128 + (codepoint / 4096) % 64
  val b2 = if (width == 3) 128 + codepoint % 64 else 128 + (codepoint / 64) % 64
  val b3 = 128 + codepoint % 64
  val next_status = if (at_end) "Complete" else if (broken and policy == "Strict") "Invalid" else if (width > budget or byte_cursor + width > capacity) "Cut" else "Advanced"
  val written = if (width == 1) dst.put(byte_cursor, b0)
    else if (width == 2) dst.put(byte_cursor, b0).put(byte_cursor + 1, b1)
    else if (width == 3) dst.put(byte_cursor, b0).put(byte_cursor + 1, b1).put(byte_cursor + 2, b2)
    else dst.put(byte_cursor, b0).put(byte_cursor + 1, b1).put(byte_cursor + 2, b2).put(byte_cursor + 3, b3)

  action initialize(us: List[int], p: str, cap: int, b: int): bool = all {
    units' = us, policy' = p, capacity' = cap, initial_budget' = b,
    initial_dst' = Map(0 -> 165, 1 -> 166, 2 -> 167, 3 -> 168, 4 -> 169, 5 -> 170),
    dst' = Map(0 -> 165, 1 -> 166, 2 -> 167, 3 -> 168, 4 -> 169, 5 -> 170),
    unit_cursor' = 0, byte_cursor' = 0, budget' = b, status' = "Ready", op' = "init"
  }
  action init = {
    nondet us = Set([], [65, 66], [127], [128], [2047], [2048], [55295], [57344], [65535], [55296], [56320], [55296, 65], [56320, 55296], [55296, 56320], [56319, 57343], [65, 55296, 56320], [65, 55296]).oneOf()
    nondet p = Set("Strict", "Replace").oneOf()
    nondet cap = 0.to(5).oneOf()
    nondet b = 0.to(5).oneOf()
    initialize(us, p, cap, b)
  }
  // Values of the old state are bound before the assignments: Quint's Veil backend refuses
  // assignments that read one another through a definition.
  action step = {
    val reached = next_status
    val stored = if (reached == "Advanced") written else dst
    val unit_after = if (reached == "Advanced") unit_cursor + (if (pair) 2 else 1) else unit_cursor
    val byte_after = if (reached == "Advanced") byte_cursor + width else byte_cursor
    val budget_after = if (reached == "Advanced") budget - width else budget
    all {
      status == "Ready" or status == "Advanced",
      units' = units, policy' = policy, capacity' = capacity, initial_budget' = initial_budget, initial_dst' = initial_dst,
      status' = reached, op' = "step",
      dst' = stored,
      unit_cursor' = unit_after,
      byte_cursor' = byte_after,
      budget' = budget_after
    }
  }
  val safe = all {
    unit_cursor >= 0, unit_cursor <= units.length(), byte_cursor >= 0,
    byte_cursor <= capacity, capacity <= 5, budget >= 0,
    budget == initial_budget - byte_cursor,
    0.to(5).forall(i => i < byte_cursor or dst.get(i) == initial_dst.get(i)),
    status != "Complete" or unit_cursor == units.length()
  }
  run two_ascii_run = initialize([65, 66], "Strict", 2, 1).then(step).then(step)
}
