//go:build linux || darwin

package shim

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/color"
	"image/png"
	"io"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"testing"
	"time"

	"github.com/Shougo/goda-term.vim/pty"
)

// With GODA_TERM_SHIM_TEST, the test binary is the shim of its arguments.
func TestMain(m *testing.M) {
	if os.Getenv("GODA_TERM_SHIM_TEST") != "" {
		os.Exit(Run(os.Args[1:]))
	}
	os.Exit(m.Run())
}

func testPNG(t *testing.T, w, h int) string {
	t.Helper()
	img := image.NewNRGBA(image.Rect(0, 0, w, h))
	for y := range h {
		for x := range w {
			img.Set(x, y, color.NRGBA{255, uint8(x), uint8(y), 255})
		}
	}
	var b bytes.Buffer
	if err := png.Encode(&b, img); err != nil {
		t.Fatal(err)
	}
	return base64.StdEncoding.EncodeToString(b.Bytes())
}

// shim runs script (sh) in the shim, in a terminal of 24x80 for the
// editor, and is what the editor's terminal gets.
func shim(t *testing.T, editor, script string, code ...int) string {
	t.Helper()
	return shimEnv(t, []string{EnvEditor + "=" + editor, EnvCell + "=8x16"}, script, code...)
}

// shimEnv is shim with the environment env of the shim.
func shimEnv(t *testing.T, env []string, script string, code ...int) string {
	t.Helper()
	master, slave, err := pty.Open()
	if err != nil {
		t.Fatal(err)
	}
	defer master.Close()
	_ = setWinsize(slave.Fd(), winsize{row: 24, col: 80})
	cmd := exec.Command(os.Args[0], "sh", "-c", script)
	cmd.Env = append(append(os.Environ(), "GODA_TERM_SHIM_TEST=1"), env...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = slave, slave, slave
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true, Ctty: 0}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	slave.Close()
	done := make(chan []byte)
	go func() {
		b, _ := io.ReadAll(master)
		done <- b
	}()
	select {
	case b := <-done:
		err := cmd.Wait()
		if got := cmd.ProcessState.ExitCode(); len(code) > 0 && got != code[0] || len(code) == 0 && err != nil {
			t.Errorf("exit: %v", err)
		}
		return string(b)
	case <-time.After(10 * time.Second):
		cmd.Process.Kill()
		t.Fatal("not ended")
	}
	return ""
}

func TestShim(t *testing.T) {
	data := testPNG(t, 20, 30)
	// An image (3x2 cells of 8x16), a query, the pixels of the terminal,
	// and the cell size (CSI 16t, answered in its input).
	script := `printf 'before\n\033_Ga=T,f=100;` + data + `\033\\\nafter\n'
stty -echo -icanon min 1; printf '\033_Ga=q,i=5,f=24,s=1,v=1;AAAA\033\\'
echo "query: $(head -c 11 | od -c | head -1 | cut -c8-50)"
stty size; echo pid=$$`
	for _, editor := range []string{"nvim", "vim"} {
		out := shim(t, editor, script)
		if !strings.Contains(out, "before") || !strings.Contains(out, "after") {
			t.Fatalf("%s: %q", editor, out)
		}
		switch editor {
		case "nvim":
			if !strings.Contains(out, "\x1b_Ga=T,f=100,t=d,U=1,i=") || !strings.Contains(out, "\x1b_goda-term-shim;pid=") {
				t.Errorf("nvim: %q", out[:min(len(out), 300)])
			}
		case "vim":
			if !strings.Contains(out, "\x1b]51;[\"call\",\"Tapi_goda_term_image\",\"a=T,f=100,t=d,U=1,i=") ||
				!strings.Contains(out, "\x1b]51;[\"call\",\"Tapi_goda_term_shim\",[\"pid\",\"") {
				t.Errorf("vim: %q", out[:min(len(out), 300)])
			}
		}
		// The placeholders: 2 rows, the second under the first.
		if c := strings.Count(out, "\U0010EEEE"); c != 6 || !strings.Contains(out, "\x1b[3D\n") {
			t.Errorf("%s: %d placeholders in %q", editor, c, out)
		}
		if !strings.Contains(out, "24 80") {
			t.Errorf("%s: size %q", editor, out)
		}
		if !strings.Contains(out, "033   _   G   i   =   5   ;   O   K 033") {
			t.Errorf("%s: query %q", editor, out)
		}
	}
}

// Without EnvCell, no images: the output goes as it is, and the size of
// the terminal has no pixels.
func TestShimNoImages(t *testing.T) {
	const apc = "\x1b_Ga=T,f=100;AAAA\x1b\\"
	out := shimEnv(t, []string{EnvEditor + "=vim"},
		`printf '\033_Ga=T,f=100;AAAA\033\\\n'; stty size`)
	if !strings.Contains(out, apc) || strings.Contains(out, "\U0010EEEE") ||
		!strings.Contains(out, "\x1b]51;[\"call\",\"Tapi_goda_term_shim\",[\"pid\",\"") ||
		!strings.Contains(out, "24 80") {
		t.Errorf("%q", out)
	}
}

// The exit code is that of the command.
func TestShimExitCode(t *testing.T) {
	if out := shim(t, "nvim", "echo hi; exit 3", 3); !strings.HasSuffix(out, "hi\r\n") {
		t.Errorf("%q", out)
	}
}

// GVim: the image in a file (RGBA at 3x2 cells of 8x16), and its marker
// then spaces in its cells.
func TestShimGVim(t *testing.T) {
	data := testPNG(t, 20, 30)
	out := shim(t, "gvim", `printf '\033_Ga=T,f=100;`+data+`\033\\\nafter\n'`)
	const call = "\x1b]51;[\"call\",\"Tapi_goda_term_gui_image\","
	i := strings.Index(out, call)
	if i < 0 {
		t.Fatalf("%q", out)
	}
	end := strings.Index(out[i:], "]\x07")
	var arg struct {
		ID, Width, Height, Cols, Rows int
		Path                          string
	}
	if err := json.Unmarshal([]byte(out[i+len(call):i+end]), &arg); err != nil {
		t.Fatal(err)
	}
	defer os.Remove(arg.Path)
	if arg.ID != 1 || arg.Width != 24 || arg.Height != 32 || arg.Cols != 3 || arg.Rows != 2 {
		t.Errorf("%+v", arg)
	}
	if st, err := os.Stat(arg.Path); err != nil || st.Size() != 24*32*4 {
		t.Errorf("%v %v", st, err)
	}
	cells := out[i+end+2:]
	if want := gvimMarker(1) + "  \x1b[3D\n   \r\nafter"; !strings.HasPrefix(cells, want) {
		t.Errorf("%q, want %q", cells, want)
	}
	if gvimMarker(112*112+113) != "\U0010EEEÉ́́" {
		t.Errorf("%q", gvimMarker(112*112+113))
	}
}

// Vim: the OSC relayed after themselves, and the query of OSC 7501
// answered in the input of the job.
func TestShimOSC(t *testing.T) {
	n := len(statusReply)
	out := shimEnv(t, []string{EnvEditor + "=vim"}, `printf '\033]7501;state=working\033\\'
stty -echo -icanon min 1; printf '\033]7501;?\033\\'
echo "reply: $(head -c `+strconv.Itoa(n)+` | tr '\033' E)"`)
	want := "\x1b]7501;state=working\x1b\\\x1b]51;[\"call\",\"Tapi_goda_term_osc\",\"7501;state=working\"]\x07"
	if !strings.Contains(out, want) || strings.Contains(out, "\"7501;?\"") ||
		!strings.Contains(out, "reply: E]7501;?:states=") {
		t.Errorf("%q", out)
	}
	// Neovim gets them itself.
	if out := shimEnv(t, []string{EnvEditor + "=nvim"}, `printf '\033]9;hi\007'`); strings.Contains(out, "Tapi_goda_term_osc") {
		t.Errorf("nvim: %q", out)
	}
}

// A password read (no echo): said to the editor, and done when a line is
// typed; said again for a new prompt.
func TestShimPassword(t *testing.T) {
	master, slave, err := pty.Open()
	if err != nil {
		t.Fatal(err)
	}
	defer master.Close()
	_ = setWinsize(slave.Fd(), winsize{row: 24, col: 80})
	cmd := exec.Command(os.Args[0], "sh", "-c", `echo start; stty -echo
for i in 1 2; do printf 'Password: '; read -r pw; echo; echo "got:$pw"; done
stty echo; echo end; sleep 0.3`)
	cmd.Env = append(os.Environ(), "GODA_TERM_SHIM_TEST=1", EnvEditor+"=vim")
	cmd.Stdin, cmd.Stdout, cmd.Stderr = slave, slave, slave
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true, Ctty: 0}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	slave.Close()
	defer cmd.Process.Kill()
	const on = `"password","1"`
	const off = `"password","0"`
	var out strings.Builder
	// wait reads until the output has want n times.
	wait := func(want string, n int) {
		t.Helper()
		buf := make([]byte, 4096)
		deadline := time.Now().Add(5 * time.Second)
		for strings.Count(out.String(), want) < n {
			if time.Now().After(deadline) {
				t.Fatalf("no %q: %q", want, out.String())
			}
			k, err := master.Read(buf)
			out.Write(buf[:k])
			if err != nil {
				t.Fatalf("%v: %q", err, out.String())
			}
		}
	}
	wait(on, 1)
	master.WriteString("one\r")
	wait("got:one", 1)
	wait(on, 2)
	master.WriteString("two\r")
	wait("end", 1)
	wait(off, 2)
	s := out.String()
	if strings.Count(s, on) != 2 || strings.Index(s, on) < strings.Index(s, "start") {
		t.Errorf("%q", s)
	}
}
