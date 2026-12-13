package shim

import (
	"bytes"
	"encoding/base64"
	"regexp"
	"strconv"
	"strings"
	"testing"
)

// The frames of a video (mpv --vo=kitty) at the same place keep the id
// of the first one: each replaces the image before it.
func TestFramesReplace(t *testing.T) {
	// (The files of the images of GVim.)
	t.Setenv("TMPDIR", t.TempDir())
	frame := func(at string, w, h int) string {
		raw := base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{0x80}, w*h*3))
		return "\x1b[" + at + "H\x1b_Ga=T,f=24,s=" + strconv.Itoa(w) + ",v=" + strconv.Itoa(h) + ",C=1,q=2;" + raw + "\x1b\\"
	}
	ids := regexp.MustCompile(`U=1,i=(\d+)`)
	for _, editor := range []string{"nvim", "gvim"} {
		w := &writer{editor: editor, pid: 1}
		f := w.filter(8, 16, 24, 80)
		var got []string
		for _, in := range []string{
			frame("0;0", 16, 32), frame("0;0", 16, 32),
			// Elsewhere, or of another size: a new image.
			frame("2;1", 16, 32), frame("2;1", 32, 32), frame("2;1", 32, 32),
		} {
			out := string(f.Write([]byte(in)))
			if editor == "gvim" {
				m := regexp.MustCompile(`"id":(\d+)`).FindStringSubmatch(out)
				if m == nil {
					t.Fatalf("gvim: %q", out)
				}
				got = append(got, m[1])
				continue
			}
			m := ids.FindStringSubmatch(out)
			if m == nil {
				t.Fatalf("nvim: %q", out)
			}
			// Back where CSI H put the cursor, not DECSC: that is the
			// cursor of the alternate screen in Vim.
			if strings.Contains(out, "\x1b7") || !strings.HasSuffix(out, "\x1b[39m\x1b["+in[2:strings.Index(in, "H")+1]) {
				t.Errorf("nvim: the cursor %q", out[max(len(out)-40, 0):])
			}
			got = append(got, m[1])
		}
		if got[0] != got[1] || got[1] == got[2] || got[2] == got[3] || got[3] != got[4] {
			t.Errorf("%s: ids %v", editor, got)
		}
	}
}
