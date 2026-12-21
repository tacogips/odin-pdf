package outline_policy

import "../scalar"
import "core:strings"
import "core:unicode/utf8"

// Title decoding policy. Raw PDF string bytes become UTF-8:
//   FE FF            UTF-16BE, odd tail discarded, isolated surrogate -> U+FFFD
//   EF BB BF         UTF-8 after the mark, each invalid byte -> U+FFFD
//   otherwise        valid UTF-8 as is; else every byte is its same-valued scalar
// Unicode White_Space is trimmed from both ends. The result is counted exactly, then written
// in a second pass; there is no terminator or padding.

Title_Mode :: enum u8 {
	Utf16,
	Utf8_Lossy,
	Utf8_Valid,
	Bytes,
}

Title_Measure :: struct {
	mode:  Title_Mode,
	start: int, // raw offset after any mark
	skip:  int, // encoded bytes of leading whitespace
	bytes: int, // exact encoded length after trimming
}

@(private)
title_mode :: proc(raw: []u8) -> (Title_Mode, int) {
	if len(raw) >= 2 && raw[0] == 0xfe && raw[1] == 0xff {
		return .Utf16, 2
	}
	if len(raw) >= 3 && raw[0] == 0xef && raw[1] == 0xbb && raw[2] == 0xbf {
		return .Utf8_Lossy, 3
	}
	if utf8.valid_string(string(raw)) {
		return .Utf8_Valid, 0
	}
	return .Bytes, 0
}

// Next scalar and its raw width, or false at the end.
@(private)
title_next :: proc(raw: []u8, mode: Title_Mode, at: int) -> (r: rune, width: int, ok: bool) {
	switch mode {
	case .Utf16:
		if at + 2 > len(raw) {
			return 0, 0, false // an odd trailing byte is discarded
		}
		units: [2]u16
		units[0] = u16(raw[at]) << 8 | u16(raw[at + 1])
		count := 1
		if at + 4 <= len(raw) {
			units[1] = u16(raw[at + 2]) << 8 | u16(raw[at + 3])
			count = 2
		}
		s := scalar.next(units[:count], .Replace)
		return rune(s.value), 2 * s.units, true
	case .Utf8_Lossy, .Utf8_Valid:
		if at >= len(raw) {
			return 0, 0, false
		}
		r, width = utf8.decode_rune(raw[at:])
		return r, width, true
	case .Bytes:
		if at >= len(raw) {
			return 0, 0, false
		}
		return rune(raw[at]), 1, true
	}
	return 0, 0, false
}

title_measure :: proc(raw: []u8) -> Title_Measure {
	mode, start := title_mode(raw)
	m := Title_Measure {
		mode  = mode,
		start = start,
	}
	pos := 0 // encoded bytes so far
	first := -1
	end := 0
	at := start
	for {
		r, width, ok := title_next(raw, mode, at)
		if !ok {
			break
		}
		at += width
		n := utf8.rune_size(r)
		if !strings.is_space(r) {
			if first < 0 {
				first = pos
			}
			end = pos + n
		}
		pos += n
	}
	if first >= 0 {
		m.skip = first
		m.bytes = end - first
	}
	return m
}

// Write exactly m.bytes bytes. `dst` must have that length.
title_fill :: proc(raw: []u8, m: Title_Measure, dst: []u8) {
	pos := 0
	out := 0
	at := m.start
	for out < m.bytes {
		r, width, ok := title_next(raw, m.mode, at)
		if !ok {
			return
		}
		at += width
		enc, n := utf8.encode_rune(r)
		for k in 0 ..< n {
			if pos >= m.skip && out < m.bytes {
				dst[out] = enc[k]
				out += 1
			}
			pos += 1
		}
	}
}
