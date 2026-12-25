// Package shim runs a command of the terminal of Vim or Neovim in a pseudo
// terminal of its own, so that the images it shows with the kitty graphics
// protocol reach the terminal that the editor runs in: the terminal of Vim
// drops the APC of the protocol, and that of Neovim gives it to TermRequest
// but does not move its cursor down over the image.
//
// The shim reads the output of the command (goda-term.vim's kitty),
// answers its graphics queries and the size of a cell (CSI 14t, 16t, 18t,
// and the pixels of its terminal for TIOCGWINSZ), and writes each image as the
// Unicode placeholders of the protocol: text, that the terminal of the
// editor keeps, scrolls and clips as any other. The image itself goes to
// the editor, which sends it to its own terminal as a virtual placement
// (U=1): in Neovim an APC (TermRequest), in Vim an OSC 51 that calls
// Tapi_goda_term_image() (the terminal API). The terminal draws the image
// at the placeholders (kitty, Ghostty, ng).
//
// GVim has no terminal to draw them: there the image goes to a file (RGBA,
// at the size of its cells) that Tapi_goda_term_gui_image() reads, and
// the first cell of the image is a marker of its id, that Vim finds in
// the buffer to show the image in a popup there (gvimMarker).
package shim

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image/png"
	"os"
	"strconv"
	"strings"
	"sync/atomic"

	"github.com/Shougo/goda-term.vim/kitty"
)

// The environment of the shim, given by the UI: EnvEditor is "nvim",
// "vim" or "gvim" (how what the shim says goes to it), EnvCell the size of a
// cell in pixels ("10x20"), when the images are shown (unset: they are
// not, and the output goes as it is). The command does not get them.
const (
	EnvEditor = "GODA_TERM_IMAGE_SHIM"
	EnvCell   = "GODA_TERM_IMAGE_CELL"
)

// chunk is the size of the base64 data of an APC: Vim does not call the
// terminal API for an OSC 51 much longer (5000 bytes do, 200000 do not).
const chunk = 4096

// writer writes the images of a terminal of the editor.
type writer struct {
	editor string
	// pid: of the shim, in the image ids.
	pid   uint32
	count atomic.Uint32
	// last is the image placed last at a place (kitty.Placed.At), and its
	// id: the next one placed there in the same cells replaces it (a frame
	// of a video), with its id.
	last struct {
		at         string
		cols, rows int
		id         uint32
	}
}

// reuse is the id of the image p: that of the last one, when p replaces
// it, or a new one (fresh).
func (w *writer) reuse(p kitty.Placed, fresh func() uint32) uint32 {
	l := &w.last
	if p.At != "" && p.At == l.at && p.Cols == l.cols && p.Rows == l.rows {
		return l.id
	}
	id := fresh()
	l.at, l.cols, l.rows, l.id = p.At, p.Cols, p.Rows, id
	return id
}

// newID is a new image id of 24 bits, all in the color of the
// placeholders: Vim draws two combining characters of a cell only
// ('maxcombine'), not the third one, of the high byte of a longer id. Its
// first two bits 01 (those of goda-term-ui-shell are 1, and vim.ui.img
// counts from 1), then 12 bits of the shim's process and 10 of a count.
func (w *writer) newID() uint32 {
	n := w.count.Add(1) & 0x3ff
	return 0x400000 | (w.pid&0xfff)<<10 | n
}

// apc is the graphics command of control and payload, as the editor gets
// it: in Neovim the APC itself; in Vim an OSC 51 calling
// Tapi_goda_term_image() with the body of the APC.
func (w *writer) apc(control, payload string) string {
	body := control
	if payload != "" {
		body += ";" + payload
	}
	if w.editor == "vim" {
		arg, _ := json.Marshal(body)
		return "\x1b]51;[\"call\",\"Tapi_goda_term_image\"," + string(arg) + "]\x07"
	}
	return "\x1b_G" + body + "\x1b\\"
}

// notify is the message kind with value for the editor (not an image): in
// Neovim an APC "goda-term-shim;kind=value" (TermRequest), in Vim an OSC
// 51 calling Tapi_goda_term_shim() with [kind, value].
func (w *writer) notify(kind, value string) string {
	if w.editor == "vim" || w.editor == "gvim" {
		arg, _ := json.Marshal([]string{kind, value})
		return "\x1b]51;[\"call\",\"Tapi_goda_term_shim\"," + string(arg) + "]\x07"
	}
	return "\x1b_goda-term-shim;" + kind + "=" + value + "\x1b\\"
}

// transmit is the image p (as PNG) for the editor, a virtual placement of
// the id in cols x rows cells. (Vim takes only this form: s:apc of
// autoload/goda_term/ui/terminal/image.vim.)
func (w *writer) transmit(id uint32, p kitty.Placed) string {
	var b bytes.Buffer
	// Fast rather than small: a video sends an image for each frame.
	e := png.Encoder{CompressionLevel: png.BestSpeed}
	if err := e.Encode(&b, p.Image); err != nil {
		return ""
	}
	data := base64.StdEncoding.EncodeToString(b.Bytes())
	var out strings.Builder
	for pos := 0; pos < len(data); pos += chunk {
		end := min(pos+chunk, len(data))
		m := 1
		if end == len(data) {
			m = 0
		}
		control := "m=" + strconv.Itoa(m)
		if pos == 0 {
			control = fmt.Sprintf("a=T,f=100,t=d,U=1,i=%d,c=%d,r=%d,q=2,m=%d", id, p.Cols, p.Rows, m)
		}
		out.WriteString(w.apc(control, data[pos:end]))
	}
	return out.String()
}

// placeholders is the text of the placeholders of the image id, cols x
// rows cells from the cursor: the cursor moves to the cell after its last
// row (moves, as kitty does), or stays (back at at, keep). The first cell
// of each row has its row and column (0); the others go on from it. The id
// has 24 bits: no third diacritic.
func placeholders(id uint32, cols, rows int, moves bool, at string) string {
	var b strings.Builder
	save, restore := keep(moves, at)
	b.WriteString(save)
	fmt.Fprintf(&b, "\x1b[38;2;%d;%d;%dm", id>>16&0xff, id>>8&0xff, id&0xff)
	for r := range min(rows, kitty.MaxPlaceholderRows) {
		if r > 0 {
			// Down (a new line at the bottom), back to the column.
			fmt.Fprintf(&b, "\x1b[%dD\n", cols)
		}
		b.WriteRune(kitty.PlaceholderRune)
		b.WriteRune(kitty.DiacriticRune(r))
		b.WriteRune(kitty.DiacriticRune(0))
		b.WriteString(strings.Repeat(string(kitty.PlaceholderRune), max(cols-1, 0)))
	}
	b.WriteString("\x1b[39m")
	b.WriteString(restore)
	return b.String()
}

// keep is what keeps the cursor where it is, around the cells of an image
// that does not move it (!moves): back where CSI H put it (at, the
// parameters of that), or else saved and restored (DECSC, DECRC). (DECSC
// in the alternate screen would overwrite the cursor that leaving it
// restores, in the terminal of Vim: after mpv, the prompt was on the
// first line.)
func keep(moves bool, at string) (save, restore string) {
	switch {
	case moves:
		return "", ""
	case at != "":
		return "", "\x1b[" + at + "H"
	}
	return "\x1b7", "\x1b8"
}

// filter is the kitty.Filter of a terminal of rows x cols cells of cw x ch
// pixels, that writes the images as placeholders.
func (w *writer) filter(cw, ch, rows, cols int) *kitty.Filter {
	f := kitty.New(cw, ch, rows, cols)
	if w.editor == "gvim" {
		f.Place = func(p kitty.Placed, moves bool) string {
			return w.gui(p, moves, cw, ch)
		}
		// (The placeholders of the command are not drawn.)
		return f
	}
	f.Place = func(p kitty.Placed, moves bool) string {
		id := w.reuse(p, w.newID)
		return w.transmit(id, p) + placeholders(id, p.Cols, p.Rows, moves, p.At)
	}
	f.PlaceVirtual = func(id uint32, p kitty.Placed) string {
		// The command writes the placeholders, with its id.
		return w.transmit(id, p)
	}
	return f
}

// gvimMarker is the marker of the image n in GVim, in its first cell: the
// placeholder character, then the digits of n in base 112 as three
// combining characters, U+0300 + digit (the most significant first).
func gvimMarker(n uint32) string {
	return string([]rune{kitty.PlaceholderRune,
		rune(0x300 + n/112/112%112), rune(0x300 + n/112%112), rune(0x300 + n%112)})
}

// gui is the image p for GVim: its data in a file for
// Tapi_goda_term_gui_image(), and its cells, the marker of its id then
// spaces.
func (w *writer) gui(p kitty.Placed, moves bool, cw, ch int) string {
	n := w.reuse(p, func() uint32 { return w.count.Add(1) % (112 * 112 * 112) })
	width, height := p.Cols*cw, p.Rows*ch
	f, err := os.CreateTemp("", "goda-term-image-*.rgba")
	if err != nil {
		return ""
	}
	_, err = f.Write(kitty.Scale(p.Image, width, height).Pix)
	if cerr := f.Close(); err != nil || cerr != nil {
		os.Remove(f.Name())
		return ""
	}
	arg, _ := json.Marshal(map[string]any{
		"id": n, "path": f.Name(), "width": width, "height": height,
		"cols": p.Cols, "rows": p.Rows,
	})
	var b strings.Builder
	b.WriteString("\x1b]51;[\"call\",\"Tapi_goda_term_gui_image\"," + string(arg) + "]\x07")
	save, restore := keep(moves, p.At)
	b.WriteString(save)
	for r := range p.Rows {
		if r > 0 {
			fmt.Fprintf(&b, "\x1b[%dD\n", p.Cols)
			b.WriteString(strings.Repeat(" ", p.Cols))
			continue
		}
		b.WriteString(gvimMarker(n))
		b.WriteString(strings.Repeat(" ", max(p.Cols-1, 0)))
	}
	b.WriteString(restore)
	return b.String()
}

// cellSize is the size of a cell of EnvCell ("WxH"), 10x20 without it.
func cellSize(s string) (w, h int) {
	a, b, ok := strings.Cut(s, "x")
	w, _ = strconv.Atoi(a)
	h, _ = strconv.Atoi(b)
	if !ok || w <= 0 || h <= 0 {
		return 10, 20
	}
	return w, h
}

// environ is that of the command: without those of the shim.
func environ() []string {
	var env []string
	for _, e := range os.Environ() {
		if strings.HasPrefix(e, EnvEditor+"=") || strings.HasPrefix(e, EnvCell+"=") {
			continue
		}
		env = append(env, e)
	}
	return env
}
