# odin-pdf

A read-only PDF library for Odin dev-2026-12. The first backend targets macOS
using CoreGraphics and PDFKit. No external runtime or application dependencies.

Add this repository as a submodule at `vendor/odin-pdf` and import it as
`import pdf "vendor/odin-pdf"` from your root package.

```odin
inspect :: proc(bytes: []u8) {
    doc, facts := pdf.open_bytes(bytes, {text = true, text_page_limit = 100_000})
    if facts.status != .Ok {return}
    defer pdf.close(&doc)
    if facts.page_count == 0 || facts.page_count > 100_000 {return}
    page := pdf.text(doc, 1, 4096)
    if page.status != .Ok {return}
    defer delete(page.units)
    // page.total_units is the full length before truncation.
}
```

Pages start at 1. Geometry returns raw crop and media boxes in PDF points
and the rotation angle. Opening copies the input. Keep exactly one owner.
Serialize access, close it after all borrowers finish, and free any returned
UTF-16 slice separately. A bounded prefix can split a surrogate pair.

The portable `scalar` package provides nonallocating UTF-16 scalar and
UTF-8 prefix operations. `next` reports the scalar value, UTF-16 units and
UTF-8 width, or end/invalid. `Strict` rejects an isolated surrogate;
`Replace` consumes one isolated surrogate and represents it as U+FFFD.
Valid surrogate pairs are always consumed together.

`take_utf8` writes into caller-owned storage and returns the consumed unit
count, written byte count, remaining `u64` byte budget, and stop status.
It stops at end, an invalid scalar, or before a scalar that exceeds either
the remaining budget or destination capacity. End and invalid are checked
before capacity. No bytes of a scalar are written unless the entire scalar
fits both limits; bytes after the written prefix remain untouched. The
destination capacity and counts are limited by Odin slice lengths and `int`.

`step_utf8` performs one such transition. Start with zero counts and the
desired budget, and resume only with the returned state, the same source
and destination slices, and the same policy. Source and destination must
not overlap. The caller retains ownership of both slices.

## Outline

`outline(doc, allocator, work_budget)` reads the document outline without reopening the
file. It borrows a live `Document` under the same serialization rule as text
and geometry and returns an `Outline_Result` that owns its rows. Release it
exactly once with `release_outline(&result)` while the allocator is still
live. Release frees every title and the row slice with their original sizes,
clears the result, and tolerates nil, a zero result and repeated calls.
Copies of a result borrow. Rows survive input mutation and `close`.

```odin
result := pdf.outline(doc)
defer pdf.release_outline(&result)
if result.status != .Ok {return}
for item in result.items {
    // item.title: owned UTF-8, never empty
    // item.depth: zero at the top level
    // item.has_page, item.page: one-based, 1 through Doc_Facts.page_count
}
```

The optional named `work_budget` (u64) lets a caller lower the per-call work
allowance. The default and ceiling are 64,000,000 units; a larger request, up
to the maximum u64, is clamped to the ceiling, so it never raises any limit
(rows 20,000, 16 MiB of title bytes and depths 15 and 63 are fixed). Zero
allows no positive debit: reading the catalog already costs work, so a walk
that needs any charge returns `Work_Limit` with no rows, while a closed
document is still `Invalid`. A budget equal to the measured cost succeeds and
one unit less returns `Work_Limit`. The caller derives its own budget and
handles its own arithmetic overflow; no application formula lives here, and
nothing is retained between calls.

```odin
result := pdf.outline(doc, work_budget = 1_000_000)
```

Rows come in stable depth-first order (first child before next sibling).
`has_page` is false and `page` is zero when the destination cannot be
resolved to a page of this document, so a first page and a missing page stay
distinct. Converting to zero-based indices, bookmark-to-flat fallbacks and any
presentation policy belong to the caller. Statuses: `Ok` (possibly no rows),
`Invalid` (zero or closed document), `No_Memory`, `Entry_Limit` (more than
20,000 eligible rows), `Byte_Limit` (more than 16 MiB of UTF-8 title bytes),
`Work_Limit` (the per-call work budget was exhausted) and `Overflow`. Every
status other than `Ok` publishes no rows. A rejected encrypted open already
yields a zero handle, which reports `Invalid`.

Destinations are direct `/Dest` arrays, names and strings, or the `/D` of an
exact `/GoTo` action, resolved through the legacy `/Dests` dictionary and the
`/Names /Dests` tree. The first operand of a destination array must be one of
the document's own pages. Remote actions, files, URLs and action chains are
never followed or executed. Titles are decoded from UTF-16BE (`FE FF`), UTF-8
(`EF BB BF`) or valid UTF-8, otherwise byte for byte, and trimmed of Unicode
white space. Items nest to depth 15 and name trees to depth 63; repeated items
and cyclic trees are visited once.

The portable policy (ordering, identity sets, admission, work accounting,
title decoding and rollback) lives in `outline_policy` and imports only
`scalar`. CoreGraphics catalog access is confined to `outline_darwin.odin`.
`mise run verify:outline` runs the policy, native and consumer tests, compares
the Lean vectors with production and checks that the replay notices three
source mutants. `mise run verify:formal` checks the proofs, visits every
reachable state of the models and replays their traces on the real code.

Encrypted documents are rejected by default. The optional
`allow_unlocked_encrypted` only permits documents the OS already unlocked.
No password is attempted. Metadata-only opens skip PDFKit until
`enable_text`. The eager page limit controls automatic loading only.

The portable API lives in pdf.odin. Native handles and borrowed page
accessors belong to native_darwin.odin. Additional operating systems need
their own backend. Linux and Windows are currently unsupported.

## Development

```text
git submodule update --init
mise trust && mise install
mise run build:raven              # builds the ignored bin/raven
bin/raven veil install --check    # must say ready; see vendor/raven/README.md
mise run test
```

`mise run test` runs on macOS without optimization. `mise run test:release`
adds the optimized builds. `bin/raven verify --list` names every proof, model
and replay, and `bin/raven verify proofs/scalar.qnt` runs only what one of them
needs. Raven writes to the directory that `bin/raven home` prints. In a checkout
with old links run `bin/raven builds unlink` once.
