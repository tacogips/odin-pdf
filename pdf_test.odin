package pdf

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"

// A two-page synthetic PDF: page 1 has a crop box, /Rotate 90 and Latin text,
// page 2 is blank. Offsets of the cross-reference table are computed here.
@(private = "file")
build_pdf :: proc(header: string, a: mem.Allocator) -> []u8 {
	content := "BT /F1 24 Tf 20 60 Td (Hello PDF) Tj ET"
	objects := [6]string {
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>",
		"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 220 160] /CropBox [20 30 180 130] /Rotate 90 /Resources << /Font << /F1 5 0 R >> >> /Contents 6 0 R >>",
		"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] >>",
		"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
		"",
	}
	b := strings.builder_make(a)
	defer strings.builder_destroy(&b)
	offsets: [7]int
	strings.write_string(&b, header)
	for k in 0 ..< 6 {
		offsets[k + 1] = strings.builder_len(b)
		if k == 5 {
			fmt.sbprintf(&b, "6 0 obj\n<< /Length %d >>\nstream\n%s\nendstream\nendobj\n", len(content), content)
		} else {
			fmt.sbprintf(&b, "%d 0 obj\n%s\nendobj\n", k + 1, objects[k])
		}
	}
	xref := strings.builder_len(b)
	fmt.sbprintf(&b, "xref\n0 7\n0000000000 65535 f \n")
	for k in 1 ..= 6 {
		fmt.sbprintf(&b, "%010d 00000 n \n", offsets[k])
	}
	fmt.sbprintf(&b, "trailer\n<< /Size 7 /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", xref)
	out := make([]u8, strings.builder_len(b), a)
	copy(out, strings.to_string(b))
	return out
}

@(test)
snapshot_and_limits :: proc(t: ^testing.T) {
	bytes := build_pdf("%PDF-1.7\n", context.allocator)
	doc, facts := open_bytes(bytes, {text=true, text_page_limit=1})
	delete(bytes)
	defer close(&doc)
	testing.expect(t, facts.status == .Ok && facts.page_count == 2 && facts.minor == 7)
	testing.expect(t, text(doc,1,8).status == .Missing)
	crop, media, rotation, ok := geometry(doc,1)
	testing.expect(t, ok && rotation == 90 && media.w == 220 && crop.x == 20 && crop.h == 100)
	for n in ([2]u32{0,3}) {
		_,_,_,valid := geometry(doc,n)
		testing.expect(t,!valid)
	}
	testing.expect(t, enable_text(&doc) && enable_text(&doc))
	part := text(doc,1,3)
	defer delete(part.units)
	testing.expect(t, part.status == .Ok && part.total_units > 3 && len(part.units) == 3)
	testing.expect(t, text(doc,1,0).total_units == part.total_units)
	testing.expect(t, text(doc,2,12).total_units == 0 && text(doc,3,1).status == .Missing)
	close(&doc)
	testing.expect(t, !enable_text(&doc) && part.units[0] == 'H')
}

@(test)
reject_empty :: proc(t: ^testing.T) {
	doc, facts := open_bytes(nil)
	testing.expect(t, facts.status == .Invalid && doc == Document{})
	close(&doc)
	close(nil)
}
