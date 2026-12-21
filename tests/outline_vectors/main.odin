package main

// Prints the production admission and work-accounting decisions at zero, adjacent limits
// and maximum integers, in the exact format of the Raven Lean vector program in
// proofs/Outline.lean. The two outputs must be identical.

import "core:fmt"
import policy "../../outline_policy"

MAX_U64 :: max(u64)
MAX_INT :: max(int)

main :: proc() {
	fmt.printfln("item_size %d", size_of(policy.Item))
	works := [?]u64{0, 1, 5, 6, MAX_U64 - 1, MAX_U64}
	limits := [?]u64{0, 1, 6, MAX_U64 - 1, MAX_U64}
	costs := [?]u64{0, 1, 2, 6, MAX_U64 - 1, MAX_U64}
	for work in works {
		for limit in limits {
			for n in costs {
				w := work
				if policy.charge(&w, limit, n) {
					fmt.printfln("charge %d %d %d %d", work, limit, n, w)
				} else {
					fmt.printfln("charge %d %d %d refuse", work, limit, n)
				}
			}
		}
	}
	rows := [?]int{0, 1, 2, 19_999, 20_000, MAX_INT}
	totals := [?]u64{0, 5, 10, MAX_U64}
	limit_rows := [?]int{0, 1, 3, 20_000, MAX_INT}
	limit_bytes := [?]u64{0, 10, MAX_U64}
	sizes := [?]u64{0, 1, 6, 10, MAX_U64}
	for r in rows {
		for b in totals {
			for lr in limit_rows {
				for lb in limit_bytes {
					for n in sizes {
						verdict := policy.admit(policy.Totals{r, b}, policy.Limits{rows = lr, title_bytes = lb}, n)
						name := "ok"
						switch verdict {
						case .Entry_Limit:
							name = "entry"
						case .Byte_Limit:
							name = "bytes"
						case .Overflow:
							name = "overflow"
						case .Ok, .Invalid, .No_Memory, .Work_Limit:
						}
						fmt.printfln("admit %d %d %d %d %d %s", r, b, lr, lb, n, name)
					}
				}
			}
		}
	}
}
