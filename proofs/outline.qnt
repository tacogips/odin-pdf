module outline {
  // Bounded preorder outline walk over a small abstract graph. Node h (one-based) has
  // first and next links (zero is none), a title kind ("none", "text", "blank") with a raw
  // length, and a resolved page (zero is unresolved). All inputs are retained in every
  // state so an ITF initialization can be replayed through the production walker.
  type Frame = { h: int, d: int }
  type Row = { d: int, len: int, page: int }
  type Graph = { fs: List[int], ns: List[int], ks: List[str], ls: List[int], ps: List[int] }

  var firsts: List[int]
  var nexts: List[int]
  var kinds: List[str]
  var lens: List[int]
  var pages: List[int]
  var lim_rows: int
  var lim_bytes: int
  var lim_work: int
  var lim_depth: int
  var pending: List[Frame]
  var visited: Set[int]
  var rows: List[Row]
  var byte_count: int
  var work: int
  var status: str
  var phase: str
  var published: List[Row]
  var op: str

  pure val G1: Graph = { fs: [2, 3, 0, 0], ns: [4, 0, 0, 0], ks: ["text", "text", "blank", "text"], ls: [1, 2, 1, 1], ps: [1, 2, 0, 0] }
  pure val G2: Graph = { fs: [2, 0, 2], ns: [3, 1, 0], ks: ["text", "text", "text"], ls: [1, 1, 2], ps: [1, 2, 3] }
  pure val G3: Graph = { fs: [1], ns: [1], ks: ["none"], ls: [0], ps: [0] }
  pure val G4: Graph = { fs: [2, 3, 4, 0], ns: [0, 0, 0, 0], ks: ["text", "text", "text", "text"], ls: [1, 1, 1, 1], ps: [1, 2, 3, 1] }
  pure val G5: Graph = { fs: [2, 0, 0], ns: [3, 0, 0], ks: ["blank", "none", "text"], ls: [2, 0, 3], ps: [0, 0, 2] }
  pure val G6: Graph = { fs: [], ns: [], ks: [], ls: [], ps: [] }

  // ---- one transition, derived from the current state -------------------------------
  val top = pending[pending.length() - 1]
  val rest = pending.slice(0, pending.length() - 1)
  val h = top.h
  val d = top.d
  val w1 = work + 2
  val seen = visited.contains(h)
  val kind = kinds[h - 1]
  val len = lens[h - 1]
  val tcost = if (kind == "none") 0 else len
  val w2 = w1 + tcost
  val eligible = kind == "text" and len > 0
  val rows_full = rows.length() >= lim_rows
  val used = if (byte_count < lim_bytes) byte_count else lim_bytes
  val bytes_full = len > lim_bytes - used
  val has_next = nexts[h - 1] != 0
  val has_first = firsts[h - 1] != 0
  val w3 = w2 + (if (has_next) 1 else 0)
  val w4 = w3 + (if (has_first) 1 else 0)

  val stage =
    if (w1 > lim_work) "work_node"
    else if (seen) "repeat"
    else if (w2 > lim_work) "work_title"
    else if (eligible and rows_full) "entry"
    else if (eligible and bytes_full) "bytes"
    else if (has_next and w3 > lim_work) "work_next"
    else if (has_first and w4 > lim_work) "work_first"
    else "ok"

  val publishes = eligible and (stage == "ok" or stage == "work_next" or stage == "work_first")
  val next_rows = if (publishes) rows.append({ d: d, len: len, page: pages[h - 1] }) else rows
  val next_bytes = if (publishes) byte_count + len else byte_count
  val pushed_next = has_next and (stage == "ok" or stage == "work_first")
  val pushed_first = has_first and stage == "ok" and d + 1 <= lim_depth
  val after_next = if (pushed_next) rest.append({ h: nexts[h - 1], d: d }) else rest
  val next_pending = if (pushed_first) after_next.append({ h: firsts[h - 1], d: d + 1 }) else after_next
  val next_work =
    if (stage == "work_node") work
    else if (stage == "repeat" or stage == "work_title") w1
    else if (stage == "entry" or stage == "bytes" or stage == "work_next") w2
    else if (stage == "work_first") w3
    else w4
  val next_status =
    if (stage == "ok" or stage == "repeat") "Ok"
    else if (stage == "entry") "Entry_Limit"
    else if (stage == "bytes") "Byte_Limit"
    else "Work_Limit"
  val next_phase =
    if (next_status != "Ok") "Failed"
    else if (next_pending.length() == 0) "Done"
    else "Running"

  action setup(g: Graph, lr: int, lb: int, lw: int, ld: int): bool = all {
    firsts' = g.fs, nexts' = g.ns, kinds' = g.ks, lens' = g.ls, pages' = g.ps,
    lim_rows' = lr, lim_bytes' = lb, lim_work' = lw, lim_depth' = ld,
    visited' = Set(), rows' = [], byte_count' = 0, published' = [], op' = "init",
    pending' = if (g.fs.length() == 0 or lw < 1) [] else [{ h: 1, d: 0 }],
    work' = if (g.fs.length() == 0 or lw < 1) 0 else 1,
    status' = if (g.fs.length() > 0 and lw < 1) "Work_Limit" else "Ok",
    phase' = if (g.fs.length() == 0) "Done" else if (lw < 1) "Failed" else "Running"
  }

  action init = {
    nondet g = Set(G1, G2, G3, G4, G5, G6).oneOf()
    nondet lr = 0.to(4).oneOf()
    nondet lb = Set(0, 1, 2, 3, 5, 100).oneOf()
    nondet lw = Set(0, 1, 2, 3, 4, 5, 6, 8, 9, 12, 17, 40).oneOf()
    nondet ld = 0.to(2).oneOf()
    setup(g, lr, lb, lw, ld)
  }

  // Values of the old state are bound before the assignments: Quint's Veil backend refuses
  // assignments that read one another through a definition.
  action step = {
    val visited_after = if (stage == "work_node") visited else visited.union(Set(h))
    val rows_after = next_rows
    val bytes_after = next_bytes
    val pending_after = next_pending
    val work_after = next_work
    val status_after = next_status
    val phase_after = next_phase
    val published_after = if (phase_after == "Done") rows_after else []
    all {
      phase == "Running",
      firsts' = firsts, nexts' = nexts, kinds' = kinds, lens' = lens, pages' = pages,
      lim_rows' = lim_rows, lim_bytes' = lim_bytes, lim_work' = lim_work, lim_depth' = lim_depth,
      op' = "step",
      visited' = visited_after,
      rows' = rows_after,
      byte_count' = bytes_after,
      pending' = pending_after,
      work' = work_after,
      status' = status_after,
      phase' = phase_after,
      published' = published_after
    }
  }

  val sum_len = rows.foldl(0, (acc, r) => acc + r.len)
  val safe = all {
    rows.length() <= lim_rows,
    byte_count <= lim_bytes,
    byte_count == sum_len,
    work <= lim_work,
    pending.foldl(true, (acc, f) => acc and f.d <= lim_depth),
    (phase == "Failed") == (status != "Ok"),
    published.length() == 0 or phase == "Done",
    phase != "Done" or pending.length() == 0,
    visited.forall(v => v >= 1 and v <= firsts.length()),
    rows.length() <= visited.size()
  }

  // ---- deterministic runs for negative controls -------------------------------------
  run preorder_run = setup(G1, 10, 100, 1000, 15).then(step).then(step).then(step).then(step)
  run entry_boundary_run = setup(G1, 2, 100, 1000, 15).then(step).then(step).then(step).then(step)
  run work_exact_run = setup(G1, 10, 100, 17, 15).then(step).then(step).then(step).then(step)
  run work_short_run = setup(G1, 10, 100, 16, 15).then(step).then(step).then(step).then(step)
  run cycle_run = setup(G2, 10, 100, 1000, 15).then(step).then(step).then(step).then(step).then(step)
  run depth_run = setup(G4, 10, 100, 1000, 1).then(step).then(step)
}
