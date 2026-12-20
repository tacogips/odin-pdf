import Lean

namespace Scalar

structure State where
  units : Nat
  bytes : Nat
  budget : Nat
  buffer : Nat → UInt8

inductive Item where
  | scalar (units width : Nat) (encoding : Nat → UInt8)
  | endInput
  | invalid

inductive Status where
  | advanced | complete | cut | invalid
  deriving DecidableEq

def step (capacity : Nat) (s : State) (item : Item) : State × Status :=
  match item with
  | .endInput => (s, .complete)
  | .invalid => (s, .invalid)
  | .scalar u w encoding =>
    if w ≤ capacity - s.bytes ∧ w ≤ s.budget then
      ({ units := s.units + u, bytes := s.bytes + w,
         budget := s.budget - w,
         buffer := fun i => if s.bytes ≤ i ∧ i < s.bytes + w then
           encoding (i - s.bytes) else s.buffer i }, .advanced)
    else (s, .cut)

theorem scalar_progress (capacity source : Nat) (s : State) (u w : Nat)
    (encoding : Nat → UInt8) (hu : 0 < u) (hw : 0 < w)
    (hsource : s.units + u ≤ source) (hbytes : s.bytes ≤ capacity)
    (hroom : w ≤ capacity - s.bytes) (hbudget : w ≤ s.budget) :
    let result := step capacity s (.scalar u w encoding)
    result.2 = .advanced ∧ s.units < result.1.units ∧
    s.bytes < result.1.bytes ∧ source - result.1.units < source - s.units ∧
    result.1.units ≤ source ∧ result.1.bytes ≤ capacity ∧
    result.1.budget + w = s.budget := by
  simp [step, hroom, hbudget]
  omega

theorem scalar_byte_interval (capacity : Nat) (s : State) (u w : Nat)
    (encoding : Nat → UInt8) (hroom : w ≤ capacity - s.bytes)
    (hbudget : w ≤ s.budget) (i : Nat) :
    let result := (step capacity s (.scalar u w encoding)).1
    (s.bytes ≤ i ∧ i < s.bytes + w → result.buffer i = encoding (i - s.bytes)) ∧
    (¬ (s.bytes ≤ i ∧ i < s.bytes + w) → result.buffer i = s.buffer i) := by
  simp only [step, hroom, hbudget, and_self, ↓reduceIte]
  constructor <;> intro h <;> simp [h]

theorem budget_shortage (capacity : Nat) (s : State) (u w : Nat)
    (encoding : Nat → UInt8) (h : s.budget < w) :
    step capacity s (.scalar u w encoding) = (s, .cut) := by
  simp [step, Nat.not_le_of_gt h]

theorem destination_shortage (capacity : Nat) (s : State) (u w : Nat)
    (encoding : Nat → UInt8) (h : capacity - s.bytes < w) :
    step capacity s (.scalar u w encoding) = (s, .cut) := by
  simp [step, Nat.not_le_of_gt h]

theorem end_unchanged (capacity : Nat) (s : State) :
    step capacity s .endInput = (s, .complete) := rfl

theorem invalid_unchanged (capacity : Nat) (s : State) :
    step capacity s .invalid = (s, .invalid) := rfl

end Scalar
