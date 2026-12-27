#+build linux, freebsd, openbsd
package x11_sample

import "base:intrinsics"

import "core:os"
import "core:fmt"
import "core:math"

import "vendor:x11/xlib"
import "vendor:x11/xrender"

import stbtt "vendor:stb/truetype"

DEFAULT_FONT_NAME :: "/usr/share/fonts/google-noto/NotoSans-Regular.ttf"

// Charaters we generate glyphs in the glyphset for.
// We can only render text that contains these symbols. You can just add more glyphs to the glyphset though.
// You _can_ use x11 to render unicode texts, but this needs more work on the side.
@(rodata)
alphabet := [?]int{
	// Letters
	'a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
	'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I', 'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z',
	// Numbers
	'0', '1', '2', '3', '4', '5', '6', '7', '8', '9',
	// Whitespace
	' ',
	// Symbols
	'@', '!', '"', '#', '$', '%', '&', '\'', '(', ')', '*', ':', '+', ';', '[', '{', ',', '<', '\\', '|', '-', '=', ']', '}', '.',
	'>', '^', '~', '/', '?', '_',
}
GLYPH_COUNT :: len(alphabet)

GLYPH_ATLAS_TEXTURE_DIMENSION :: 1024
GLYPH_ATLAS_BITS_PER_PIXEL :: 32 // RGBA with 8 bits per channel each.
GLYPH_HEIGHT_SIZE :: 32
GLYPH_PADDING :: 2

// We render the text into a font-atlas via stb truetype and construct
// the glyphset for xrender in one go. For the glyphs we use a simple packing algorithm:
// Place the glyphs in order of processing from left-to-right then top-to-bottom.
// We store the hight of the currently largest glyph in the row so we can
// advance to a next row where the height of the current row is set by the largest glyph within said row.
// We also take a padding for glyphs into account because we need to keep some clearance for spacings and alignments.

// Bounding Box of a glyph in the atlas.
Atlas_Bounding_Box :: struct {
	// Upper left corner
	position: [2]i32,
	// Extends of width (.x) and height (.y)
	extends:  [2]i32,
}

stbtt_build_glyphset :: proc(
	display: ^xlib.Display,
	font_path: string = DEFAULT_FONT_NAME,
) -> (
	glyphset: xrender.GlyphSet,
	atlas: []byte,
	ok: bool,
) {
	ok = false
	data, error := os.read_entire_file(font_path, allocator = context.temp_allocator)
	if error != nil {
		fmt.println("Loading fontfile error: %v", error)
		return
	}

	info: stbtt.fontinfo
	if !stbtt.InitFont(&info, raw_data(data), 0) {
		fmt.println("Initializing Font Error")
		return
	}

	atlas = make([]byte, GLYPH_ATLAS_TEXTURE_DIMENSION * GLYPH_ATLAS_TEXTURE_DIMENSION)

	glyphs: [GLYPH_COUNT]xrender.Glyph
	metrics: [GLYPH_COUNT]xrender.XGlyphInfo
	atlas_entry: [GLYPH_COUNT]Atlas_Bounding_Box
	glyphset_graphics_buffer_size: i32

	scale := stbtt.ScaleForPixelHeight(&info, GLYPH_HEIGHT_SIZE)

	ascent, descent, lineGap: i32
	stbtt.GetFontVMetrics(&info, &ascent, &descent, &lineGap)

	ascent = i32(math.round(f32(ascent) * scale))
	descent = i32(math.round(f32(descent) * scale))

	// collect data for the metrics and the atlas

	// upper left corner of the current 'working' glyph in the atlas
	atlas_cursor := [2]i32{GLYPH_PADDING, GLYPH_PADDING}
	row_height: i32

	for codepoint, index in alphabet {

		glyph_index := stbtt.FindGlyphIndex(&info, auto_cast codepoint)

		advance, lbearing: i32
		stbtt.GetGlyphHMetrics(&info, glyph_index, &advance, &lbearing)

		advance = i32(math.round(f32(advance) * scale))
		lbearing = i32(math.round(f32(lbearing) * scale))

		above_baseline, below_baseline: i32 // above_baseline is negative in regards to the baseline
		left_from_origin, right_from_origin: i32
		stbtt.GetGlyphBitmapBox(
			&info,
			glyph_index,
			scale,
			scale,
			&left_from_origin,
			&above_baseline,
			&right_from_origin,
			&below_baseline,
		)

		width := right_from_origin - left_from_origin
		height := below_baseline - above_baseline

		// the width of the glyph when taking padding for the 'texture' (4-byte aligned rows) into account.
		stride := (width + 3) &~ 3

		// Texture packing algorithm:
		// Layout left to right, and fill from top to bottom.
		// Since we technically could have all the information here we could sort first,
		// and then place - but the atlas is large enough to not do that.
		// We track the largest glyph in the current row, so the next row starts right below the last.
		// We determine if we still fit within the current row (so we definetly have space for it).
		if atlas_cursor.x + GLYPH_PADDING + stride > GLYPH_ATLAS_TEXTURE_DIMENSION {
			atlas_cursor.x = GLYPH_PADDING
			atlas_cursor.y += row_height + GLYPH_PADDING
			row_height = 0
		}

		// Setup glyph data
		glyphs[index] = xrender.Glyph(codepoint)
		metrics[index] = xrender.XGlyphInfo {
			// Dimensions
			width  = auto_cast width,
			height = auto_cast height,
			// left upper corner relation to the origin of the glyph
			x      = auto_cast -left_from_origin,
			y      = auto_cast -above_baseline,
			// advances to the next glyph
			x_off  = auto_cast advance,
			y_off  = 0,
		}
		atlas_entry[index] = Atlas_Bounding_Box {
			// Upper left corner
			position = atlas_cursor,
			// Extends of width (.x) and height (.y)
			extends  = {stride, height},
		}

		atlas_byte_offset := GLYPH_ATLAS_TEXTURE_DIMENSION * atlas_entry[index].position.y + atlas_entry[index].position.x
		stbtt.MakeGlyphBitmap(
			&info,
			raw_data(atlas[atlas_byte_offset:]),
			width,
			height,
			GLYPH_ATLAS_TEXTURE_DIMENSION,
			scale,
			scale,
			glyph_index,
		)

		// After adding all the data, we advance the cursor for the atlas,
		// and update the row-height to keep track of the highest glyph.
		atlas_cursor.x += GLYPH_PADDING + stride
		if height > row_height {
			row_height = height
		}

		// the glyph graphics need to be aligned to 4 byte bounds in a row
		// we also call this the 'stride'
		glyphset_graphics_buffer_size += stride * height
	}

	// write atlas buffer to glyphset buffer
	xrender_glyph_graphics_buffer := make(
		[]byte,
		glyphset_graphics_buffer_size,
		allocator = context.temp_allocator,
	)

	offset := 0
	for index in 0 ..< GLYPH_COUNT {
		glyph_indexing := atlas_entry[index]

		for row in 0 ..< glyph_indexing.extends.y {

			output_stride := int(glyph_indexing.extends.x)
			source_offset :=
				(glyph_indexing.position.y + row) * GLYPH_ATLAS_TEXTURE_DIMENSION +
				glyph_indexing.position.x

			intrinsics.mem_copy_non_overlapping(
				raw_data(xrender_glyph_graphics_buffer[offset:]),
				raw_data(atlas[source_offset:]),
				output_stride,
			)
			offset += output_stride
		}
	}

	glyphset = xrender.RenderCreateGlyphSet(
		display,
		xrender.RenderFindStandardFormat(display, .A8),
	)
	xrender.RenderAddGlyphs(
		display,
		glyphset,
		raw_data(&glyphs),
		raw_data(&metrics),
		GLYPH_COUNT,
		raw_data(xrender_glyph_graphics_buffer),
		auto_cast len(xrender_glyph_graphics_buffer),
	)

	ok = true
	return
}
