#+build linux, freebsd, openbsd
package main

import "core:fmt"
import "core:strings"
/*
	Example provided by DataResearch aka. CodingChris as public domain.
	The example shows using the stb truetype librart to create an glyph-atlas texture to use with Xrender
	to render strings.

	The example is meant to show Xlib and Xrender capabilities for the vendor:x11 packages.
*/

import "vendor:x11/xlib"
import "vendor:x11/xrender"

WINDOW_WIDTH :: 800
WINDOW_HEIGHT :: 400

// Draw text using xrender.
//
// **Globals**
// 1. Expects a valid 'display' handle to xlib.
// 2. Expects 'a8_format' which is the format returned by `xrender.RenderFindStandardFormat(display, .A8)`.
// 3. Expects 'target' which is the Picture target for the window.
//
// **Input**
// - text:     The text to display. Here we take a string, but xlib expects cstring. So it will always take temporary storage.
// - glyphset: xrender Glyphset used for rendering the text.
// - baseline: Position of the baseline where textrendering starts. In this example we expect LTR (left-to-right) text layout.
// - color:    Color to draw the text in.
//
draw_text :: proc(
	text: string,
	glyphset: xrender.GlyphSet,
	baseline_position: [2]int,
	color: [4]u8,
) {

	xrender_color := xrender.XRenderColor {
		// Range is 0 to 65535 - and 255 (0xFF) times 275 is exactly that.
		red   = u16(color.r) * 257,
		green = u16(color.g) * 257,
		blue  = u16(color.b) * 257,
		alpha = u16(color.a) * 257,
	}

	// Source here acts like a brush that is masked by the glyphs from our text.
	source := xrender.RenderCreateSolidFill(display, &xrender_color)
	defer xrender.RenderFreePicture(display, source)

	cstring_text := strings.clone_to_cstring(text, allocator = context.temp_allocator)

	xrender.RenderCompositeString8(
		display,
		.Over,
		source,
		target,
		a8_format,
		glyphset,
		0,
		0,
		auto_cast baseline_position.x,
		auto_cast baseline_position.y,
		cast([^]u8)cstring_text,
		auto_cast len(cstring_text),
	)
}

// Implementation of the render-code for xrender.
// Contains clearing the windows and the rendering multiple strings as a kind of test-suite.
render :: proc(glyphset: xrender.GlyphSet) {
	CLEAR_COLOR :: xrender.XRenderColor{0x2020, 0x2424, 0x2A2A, 0xFFFF}
	background := CLEAR_COLOR

	// Clear image
	xrender.RenderFillRectangle(
		display,
		.Src,
		target,
		&background,
		0,
		0,
		WINDOW_WIDTH,
		WINDOW_HEIGHT,
	)

	// Render test. Draw all supported glyphs at least once.
	draw_text("Hello XRender!", glyphset, {40, 40}, {125, 255, 125, 255})
	draw_text("ABCEDFGHIJKLMNOPQRSTUVWXYZ", glyphset, {40, 100}, {255, 255, 255, 255})
	draw_text("abcdefghijklmnopqrstuvwxyz", glyphset, {40, 140}, {255, 255, 255, 255})
	draw_text("0123456789", glyphset, {40, 180}, {255, 255, 255, 255})
	draw_text(`@?!.,;:()[]{}<>=-*/\"#$%&'|^~_`, glyphset, {40, 220}, {255, 255, 255, 255})
	draw_text(`ASCII Emojis:  :*  ^-^"  :3  <3  :O  :D  :(  :)  >:(`, glyphset, {40, 260}, {255, 125, 125, 255})

	// Render something more complex.
	mouse_cursor_position_text := fmt.tprintf("Mouse Cursor Position: (%5v, %5v)", mouse_position.x, mouse_position.y)
	draw_text(mouse_cursor_position_text, glyphset, {40, 300}, {125, 125, 255, 255})

	_ = xlib.Flush(display)
}

initialize_x11 :: proc() {
	// Open connection to the Display-server. nil takes the default from the env-var $DISPLAY.
	display = xlib.OpenDisplay(nil)

	if display == nil {
		panic("Cannot open display.")
	}

	screen = xlib.DefaultScreen(display)

	// We don't need the event and error base integers. But we cannot just pass nil.
	// Note: This is a common quirk across several older X11 extension libraries — some check for NULL internally,
	// while libXrender assumes valid int* pointers are always supplied.
	event_base, error_base: i32
	if !xrender.RenderQueryExtension(display, &event_base, &error_base) {
		panic("XRender unavailable.")
	}

	// Query display formats.
	target_format = xrender.RenderFindVisualFormat(display, xlib.DefaultVisual(display, screen))
	a8_format = xrender.RenderFindStandardFormat(display, .A8)

	if (target_format == nil || a8_format == nil) {
		fmt.println("Determining backing formats failed.\n")
		return
	}

	window = xlib.CreateSimpleWindow(
		display,
		xlib.RootWindow(display, screen),
		100,
		100,
		WINDOW_WIDTH,
		WINDOW_WIDTH,
		0,
		xlib.BlackPixel(display, screen),
		0x20242A,
	)
	xlib.StoreName(display, window, "XRender GlyphSet")
	xlib.SelectInput(display, window, {.Exposure, .KeyPress, .PointerMotion})
	xlib.SetWMNormalHints(
		display,
		window,
		&xlib.XSizeHints {
			flags = {.PMinSize, .PMaxSize},
			min_width = WINDOW_WIDTH,
			min_height = WINDOW_HEIGHT,
			max_width = WINDOW_WIDTH,
			max_height = WINDOW_HEIGHT,
		},
	)

	// Retrive atom for the window close event, and register it.
	delete_window_atom = xlib.InternAtom(display, "WM_DELETE_WINDOW", false)
	_ = xlib.SetWMProtocols(display, window, &delete_window_atom, 1)

	gc = xlib.CreateGC(display, window, {}, nil)

	target = xrender.RenderCreatePicture(display, window, target_format, {}, nil)
	xlib.MapWindow(display, window)
}

uninitialize_x11 :: proc() {
	xrender.RenderFreePicture(display, target)

	if gc != nil do xlib.FreeGC(display, gc)
	xlib.DestroyWindow(display, window)
	if display != nil do xlib.CloseDisplay(display)
}

// initialized by initialize_x11 in the provided order

display: ^xlib.Display
screen: i32
target_format: ^xrender.XRenderPictFormat
a8_format: ^xrender.XRenderPictFormat
window: xlib.Window
gc: xlib.GC
// Render-Target
target: xrender.Picture

// This value is returned in a ClientEvent when the [x] in the window to close the application was clicked.
// As x11 doesn't take decorations for windows into account and lets this be part of client based window-managers.
// For example KWin. These send 'extension' protocol things send ClientEvents to communicate. So we query which code we get for
// the closing-window action from the window-manager - which is instead responsible for titlebar and decorations.
delete_window_atom: xlib.Atom

// Updated from the event loop and rendered to screen in the render-proc.
// Used as an intermediate storage of the last known mouse location.
mouse_position: [2]i32

main :: proc() {
	// Setup X11.
	initialize_x11()
	defer uninitialize_x11()

	// Manage the atlas and the glyphset.
	glyphset, atlas, ok := stbtt_build_glyphset(display)
	_ = atlas
	if !ok {
		panic("Creation of the glyph-atlas failed.")
	}
	defer xrender.RenderFreeGlyphSet(display, glyphset)
	defer delete(atlas)

	// Main event loop.
	running := true
	for running {
		event: xlib.XEvent
		xlib.NextEvent(display, &event)

		#partial switch (event.type) {
		case .ClientMessage:
			// Handle pressing the closing button
			if xlib.Atom(event.xclient.data.l[0]) == delete_window_atom do running = false
		case .Expose:
			if event.xexpose.count == 0 do render(glyphset)
		case .KeyPress:
			// Translate key to symbolic keycode and check for escape.
			if xlib.LookupKeysym(&event.xkey, 0) == xlib.KeySym.XK_Escape do running = false
		case .MotionNotify:
			// Mouse movement
			mouse_position.x = auto_cast event.xmotion.x
			mouse_position.y = auto_cast event.xmotion.y
			render(glyphset)
		}

		free_all(context.temp_allocator)
	}

}
