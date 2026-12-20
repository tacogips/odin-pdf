package pdf

import "core:fmt"
import "core:mem"
import "core:mem/virtual"
import CF "core:sys/darwin/CoreFoundation"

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

@(test)
invalid_nonempty :: proc(t: ^testing.T) {
 bytes := []u8{1, 2, 3, 4}
 doc, facts := open_bytes(bytes)
 testing.expect(t, facts.status == .Invalid && doc == Document{})
 close(&doc)
}

@(test)
eager_text_and_allocator :: proc(t: ^testing.T) {
 bytes := build_pdf("%PDF-1.7\n", context.allocator)
 defer delete(bytes)
 for limit in ([2]u64{0, 2}) {
  doc, facts := open_bytes(bytes, {text=true, text_page_limit=limit})
  testing.expect(t, facts.status == .Ok && facts.page_count == 2)
  storage: [size_of(virtual.Memory_Block) + 4]byte
  arena: virtual.Arena
  err := virtual.arena_init_buffer(&arena, storage[:])
  testing.expect(t, err == nil)
  failed := text(doc, 1, 8, virtual.arena_allocator(&arena))
  testing.expect(t, failed.status == .No_Memory && failed.units == nil)
  full := text(doc, 1, 64, context.allocator)
  close(&doc)
  testing.expect(t, full.status == .Ok && full.total_units == 9 && len(full.units) == 9)
  expected := [9]u16{'H','e','l','l','o',' ','P','D','F'}
  if len(full.units) == 9 {
   for i in 0..<9 { testing.expect(t, full.units[i] == expected[i]) }
  }
  delete(full.units, context.allocator)
 }
}

foreign import test_frameworks {"system:CoreFoundation.framework", "system:CoreGraphics.framework"}

@(default_calling_convention="c")
foreign test_frameworks {
 CFDataCreateMutable :: proc(allocator: rawptr, capacity: int) -> rawptr ---
 CFDataGetLength :: proc(data: rawptr) -> int ---
 CFDataGetBytePtr :: proc(data: rawptr) -> [^]u8 ---
 CFDictionaryCreateMutable :: proc(allocator: rawptr, capacity: int, keys, values: rawptr) -> rawptr ---
 CFDictionarySetValue :: proc(dict, key, value: rawptr) ---
 CGDataConsumerCreateWithCFData :: proc(data: rawptr) -> rawptr ---
 CGDataConsumerRelease :: proc(consumer: rawptr) ---
 CGPDFContextCreate :: proc(consumer: rawptr, media: ^Rect, info: rawptr) -> rawptr ---
 CGPDFContextBeginPage :: proc(ctx, info: rawptr) ---
 CGPDFContextEndPage :: proc(ctx: rawptr) ---
 CGPDFContextClose :: proc(ctx: rawptr) ---
 CGContextRelease :: proc(ctx: rawptr) ---
 @(link_name="kCGPDFContextOwnerPassword") test_owner_key: rawptr
 @(link_name="kCGPDFContextUserPassword") test_user_key: rawptr
}

@(test)
encrypted_policy :: proc(t: ^testing.T) {
 for locked in ([2]bool{false, true}) {
  data := CFDataCreateMutable(nil, 0)
  dict := CFDictionaryCreateMutable(nil, 0, nil, nil)
  owner := cast(rawptr)CF.StringCreateWithCString(nil, "owner-password", CF.StringEncoding(CF.StringBuiltInEncodings.UTF8))
  user := cast(rawptr)CF.StringCreateWithCString(nil, locked ? "user-password" : "", CF.StringEncoding(CF.StringBuiltInEncodings.UTF8))
  testing.expect(t, data != nil && dict != nil && owner != nil && user != nil)
  if data == nil || dict == nil || owner == nil || user == nil {
   if data != nil { CFRelease(data) }; if dict != nil { CFRelease(dict) }
   if owner != nil { CFRelease(owner) }; if user != nil { CFRelease(user) }
   continue
  }
  CFDictionarySetValue(dict, test_owner_key, owner)
  CFDictionarySetValue(dict, test_user_key, user)
  consumer := CGDataConsumerCreateWithCFData(data)
  testing.expect(t, consumer != nil)
  if consumer != nil {
   box := Rect{0, 0, 100, 100}
   ctx := CGPDFContextCreate(consumer, &box, dict)
   testing.expect(t, ctx != nil)
   if ctx != nil {
    CGPDFContextBeginPage(ctx, nil)
    CGPDFContextEndPage(ctx)
    CGPDFContextClose(ctx)
    CGContextRelease(ctx)
    provider := CGDataProviderCreateWithCFData(data)
    testing.expect(t, provider != nil)
    if provider != nil {
     cg := CGPDFDocumentCreateWithProvider(provider)
     testing.expect(t, cg != nil)
     if cg != nil {
      testing.expect(t, CGPDFDocumentIsEncrypted(cg) && CGPDFDocumentIsUnlocked(cg) == !locked)
      CGPDFDocumentRelease(cg)
     }
     CGDataProviderRelease(provider)
    }
    bytes := CFDataGetBytePtr(data)[:CFDataGetLength(data)]
    for allow in ([2]bool{false, true}) {
     doc, facts := open_bytes(bytes, {allow_unlocked_encrypted=allow})
     if allow && !locked {
      testing.expect(t, facts.status == .Ok && facts.page_count == 1)
      _, _, _, ok := geometry(doc, 1)
      testing.expect(t, ok)
     } else {
      testing.expect(t, facts.status == .Encrypted && doc == Document{})
     }
     close(&doc)
    }
   }
   CGDataConsumerRelease(consumer)
  }
  CFRelease(user); CFRelease(owner); CFRelease(dict); CFRelease(data)
 }
}
