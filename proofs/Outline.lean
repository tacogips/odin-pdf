import Lean

namespace Outline

/-- 2^64: every production counter is a u64 or a non-negative 64-bit int. -/
def U64 : Nat := 18446744073709551616

/-- Guarded work debit. Production: used := min work limit; refuse when n > limit - used. -/
def charge (limit work n : Nat) : Option Nat :=
  if n ≤ limit - min work limit then some (min work limit + n) else none

theorem charge_stays_within_limit {limit work n w : Nat}
    (h : charge limit work n = some w) : w ≤ limit := by
  unfold charge at h
  by_cases hn : n ≤ limit - min work limit
  · simp only [hn, ↓reduceIte] at h
    have e := Option.some.inj h
    omega
  · simp only [hn, ↓reduceIte] at h <;> cases h

theorem charge_exact_increment {limit work n w : Nat}
    (h : charge limit work n = some w) : w = min work limit + n := by
  unfold charge at h
  by_cases hn : n ≤ limit - min work limit
  · simp only [hn, ↓reduceIte] at h
    exact (Option.some.inj h).symm
  · simp only [hn, ↓reduceIte] at h <;> cases h

theorem charge_no_wrap {limit work n w : Nat} (hl : limit < U64)
    (h : charge limit work n = some w) : w < U64 := by
  have b := charge_stays_within_limit h
  omega

theorem charge_refusal_is_overrun {limit work n : Nat}
    (h : charge limit work n = none) : limit < min work limit + n := by
  unfold charge at h
  by_cases hn : n ≤ limit - min work limit
  · simp only [hn, ↓reduceIte] at h <;> cases h
  · omega

/-- Production `outline_limits`: work := min request ceiling (unsigned minimum). -/
def effective (ceiling request : Nat) : Nat := min request ceiling

theorem effective_at_most_request (c r : Nat) : effective c r ≤ r := by
  unfold effective; omega

theorem effective_at_most_ceiling (c r : Nat) : effective c r ≤ c := by
  unfold effective; omega

theorem effective_identity_below {c r : Nat} (h : r ≤ c) : effective c r = r := by
  unfold effective; omega

theorem effective_saturates_above {c r : Nat} (h : c ≤ r) : effective c r = c := by
  unfold effective; omega

/-- A successful debit under the effective limit of any u64 request cannot wrap. -/
theorem effective_charge_no_wrap {c r work n w : Nat} (hc : c < U64)
    (h : charge (effective c r) work n = some w) : w < U64 := by
  have b := charge_stays_within_limit h
  have e := effective_at_most_ceiling c r
  omega

/-- Zero effective budget admits only a zero debit and never advances work. -/
theorem effective_zero_only_free {c n w : Nat}
    (h : charge (effective c 0) 0 n = some w) : n = 0 ∧ w = 0 := by
  have b := charge_stays_within_limit h
  have e := charge_exact_increment h
  unfold effective at b e
  omega

inductive Verdict where
  | ok | entry | bytes | overflow
  deriving DecidableEq, Repr

/-- Production `admit`: row cap, then byte cap by subtraction, then representability. -/
def admit (maxInt itemSize limRows limBytes rows bytes n : Nat) : Verdict :=
  if limRows ≤ rows then .entry
  else if limBytes - min bytes limBytes < n then .bytes
  else if maxInt < n ∨ maxInt / itemSize - 1 ≤ rows then .overflow
  else .ok

theorem admit_ok_preserves_bounds {M I lr lb r b n : Nat}
    (h : admit M I lr lb r b n = Verdict.ok) (hb : b ≤ lb) :
    r + 1 ≤ lr ∧ b + n ≤ lb := by
  unfold admit at h
  by_cases h1 : lr ≤ r
  · simp only [h1, ↓reduceIte] at h <;> cases h
  · by_cases h2 : lb - min b lb < n
    · simp only [h1, h2, ↓reduceIte] at h <;> cases h
    · by_cases h3 : M < n ∨ M / I - 1 ≤ r
      · simp only [h1, h2, h3, ↓reduceIte] at h <;> cases h
      · omega

theorem admit_ok_no_wrap {M I lr lb r b n : Nat}
    (h : admit M I lr lb r b n = Verdict.ok) (hb : b ≤ lb) (hl : lb < U64) :
    b + n < U64 := by
  have e := admit_ok_preserves_bounds h hb
  omega

theorem admit_rows_first {M I lr lb r b n : Nat} (h : lr ≤ r) :
    admit M I lr lb r b n = Verdict.entry := by
  unfold admit
  simp only [h, ↓reduceIte]

theorem admit_bytes_second {M I lr lb r b n : Nat} (h1 : ¬ lr ≤ r)
    (h2 : lb - min b lb < n) : admit M I lr lb r b n = Verdict.bytes := by
  unfold admit
  simp only [h1, h2, ↓reduceIte]

/-- Committing an admitted row adds exactly one row and the exact title length. -/
def commit (rows bytes n : Nat) : Nat × Nat := (rows + 1, bytes + n)

theorem commit_exact (rows bytes n : Nat) :
    commit rows bytes n = (rows + 1, bytes + n) := rfl

-- ---------------------------------------------------------------------------------------
-- Vector program. `lean --run` prints the same lines as tests/outline_vectors, in the same
-- order, so the two outputs can be compared byte for byte.

def maxU64 : Nat := 18446744073709551615
def maxInt : Nat := 9223372036854775807
def itemSize : Nat := 24

def chargeLine (work limit n : Nat) : String :=
  match charge limit work n with
  | some v => s!"charge {work} {limit} {n} {v}"
  | none => s!"charge {work} {limit} {n} refuse"

def verdictName : Verdict → String
  | .ok => "ok"
  | .entry => "entry"
  | .bytes => "bytes"
  | .overflow => "overflow"

def admitLine (r b lr lb n : Nat) : String :=
  s!"admit {r} {b} {lr} {lb} {n} {verdictName (admit maxInt itemSize lr lb r b n)}"

def main : IO Unit := do
  IO.println s!"item_size {itemSize}"
  for work in [0, 1, 5, 6, maxU64 - 1, maxU64] do
    for limit in [0, 1, 6, maxU64 - 1, maxU64] do
      for n in [0, 1, 2, 6, maxU64 - 1, maxU64] do
        IO.println (chargeLine work limit n)
  for r in [0, 1, 2, 19999, 20000, maxInt] do
    for b in [0, 5, 10, maxU64] do
      for lr in [0, 1, 3, 20000, maxInt] do
        for lb in [0, 10, maxU64] do
          for n in [0, 1, 6, 10, maxU64] do
            IO.println (admitLine r b lr lb n)

end Outline

def main : IO Unit := Outline.main
