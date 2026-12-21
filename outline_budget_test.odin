#+build darwin
package pdf

import "core:testing"
import policy "outline_policy"

// Caller-supplied per-call work budget. Helpers live in outline_test.odin.

@(test)
outline_limits_selector_clamps_only_work :: proc(t: ^testing.T) {
	// Independent expected values: nothing here reads policy.MAX_WORK.
	requests := [?]u64{0, 1, 63_999_999, 64_000_000, 64_000_001, 1 << 32 + 1, max(u64)}
	expected := [?]u64{0, 1, 63_999_999, 64_000_000, 64_000_000, 64_000_000, 64_000_000}
	for request, i in requests {
		lim := outline_limits(request)
		testing.expectf(t, lim.work == expected[i], "request %d: work %d, expected %d", request, lim.work, expected[i])
		testing.expect_value(t, lim.rows, 20_000)
		testing.expect_value(t, lim.title_bytes, u64(16 * 1024 * 1024))
		testing.expect_value(t, lim.item_depth, 15)
		testing.expect_value(t, lim.name_depth, 63)
		// Defaults are a value copy and never change.
		testing.expect_value(t, policy.DEFAULT_LIMITS.work, u64(64_000_000))
		testing.expect_value(t, policy.DEFAULT_LIMITS.rows, 20_000)
	}
}

budget_fixtures :: proc() -> [3][]u8 {
	loops := []string {
		"<< /Next 8 0 R /First 9 0 R >>",
		"<< /Next 7 0 R /First 7 0 R >>",
		"<< /First 8 0 R /Next 8 0 R >>",
	}
	items := []string{"<< /Title (a) /Dest (a) /Next 8 0 R >>", "<< /Title (b) /Dest /b >>"}
	extras := []string{"<< /Names [(a) [3 0 R] (z) [null]] /Kids [10 0 R 9 0 R] >>", "<< /Names [(b) [4 0 R]] /Kids [9 0 R 8 0 R] >>"}
	return {
		cycle_fixture(),
		outline_pdf(loops, nil),
		outline_pdf(items, extras, "/Dests << /b [5 0 R] >> /Names << /Dests 9 0 R >>"),
	}
}

same_rows :: proc(t: ^testing.T, got, want: Outline_Result, label: int, loc := #caller_location) {
	if !testing.expectf(t, len(got.items) == len(want.items), "fixture %d: %d rows, expected %d", label, len(got.items), len(want.items), loc = loc) {
		return
	}
	for item, i in want.items {
		g := got.items[i]
		testing.expectf(
			t,
			g.title == item.title && g.depth == item.depth && g.has_page == item.has_page && g.page == item.page,
			"fixture %d row %d differs",
			label,
			i,
			loc = loc,
		)
	}
}

@(test)
outline_public_work_budget_exact_and_interleaved :: proc(t: ^testing.T) {
	fixtures := budget_fixtures()
	defer {
		for f in fixtures {
			delete(f)
		}
	}
	for bytes, f in fixtures {
		doc, ok := open_fixture(t, bytes)
		if !ok {continue}
		// Measure C with the default backend.
		base, cost := backend_outline(doc, policy.DEFAULT_LIMITS, context.allocator)
		testing.expect_value(t, base.status, Outline_Status.Ok)
		testing.expectf(t, cost > 3, "fixture %d: implausible work %d", f, cost)

		// The omitted form, an explicit allocator and the named budget all agree.
		for step in 0 ..< 3 {
			r: Outline_Result
			switch step {
			case 0:
				r = outline(doc)
			case 1:
				r = outline(doc, context.allocator)
			case:
				r = outline(doc, work_budget = max(u64))
			}
			testing.expect_value(t, r.status, Outline_Status.Ok)
			same_rows(t, r, base, f)
			release_outline(&r)
		}

		// Interleave different budgets on one live document, retaining an early result.
		retained := outline(doc, work_budget = cost)
		testing.expect_value(t, retained.status, Outline_Status.Ok)
		same_rows(t, retained, base, f)
		budgets := [?]u64{0, 1, cost - 1, cost, 64_000_001, 1 << 32 + 1, max(u64), 1, cost, 0}
		for budget in budgets {
			r := outline(doc, work_budget = budget)
			if budget >= cost {
				testing.expectf(t, r.status == .Ok, "fixture %d budget %d: %v", f, budget, r.status)
				same_rows(t, r, base, f)
			} else {
				testing.expectf(t, r.status == .Work_Limit && r.items == nil, "fixture %d budget %d: %v", f, budget, r.status)
			}
			release_outline(&r)
			again := outline(doc)
			testing.expect_value(t, again.status, Outline_Status.Ok)
			same_rows(t, again, base, f)
			release_outline(&again)
		}
		close(&doc)
		same_rows(t, retained, base, f)
		release_outline(&retained)
		release_outline(&base)

		// A closed document stays Invalid at zero.
		closed := outline(doc, work_budget = 0)
		testing.expect_value(t, closed.status, Outline_Status.Invalid)
		release_outline(&closed)
	}
}

@(test)
outline_work_budget_refusal_releases_everything :: proc(t: ^testing.T) {
	bytes := growing_fixture(40)
	defer delete(bytes)
	doc, ok := open_fixture(t, bytes)
	if !ok {return}
	defer close(&doc)
	measured, cost := backend_outline(doc, policy.DEFAULT_LIMITS, context.allocator)
	release_outline(&measured)
	testing.expectf(t, cost > 100, "implausible work %d", cost)
	// Early, mid-walk (rows already built) and one-short refusals leave no allocation.
	for budget in ([?]u64{0, 1, cost / 4, cost / 2, cost - 1}) {
		c: Counting
		a := counting_make(&c, 0)
		r := outline(doc, a, budget)
		testing.expectf(t, r.status == .Work_Limit && r.items == nil, "budget %d: %v", budget, r.status)
		testing.expectf(t, len(c.sizes) == 0 && c.bad_free == 0, "budget %d: %d blocks outstanding, %d bad frees", budget, len(c.sizes), c.bad_free)
		release_outline(&r)
		counting_destroy(&c)
	}
	// An exact fit succeeds and releases to zero balance.
	c: Counting
	a := counting_make(&c, 0)
	r := outline(doc, a, cost)
	testing.expect_value(t, r.status, Outline_Status.Ok)
	testing.expect_value(t, len(r.items), 40)
	release_outline(&r)
	testing.expectf(t, len(c.sizes) == 0 && c.bad_free == 0, "%d blocks outstanding, %d bad frees", len(c.sizes), c.bad_free)
	counting_destroy(&c)
}
