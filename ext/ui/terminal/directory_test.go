package terminal

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"testing"

	"github.com/Shougo/goda.vim/sdk"
)

// keysHost records the keys sent to the job.
type keysHost struct {
	sdk.Host
	keys string
}

func (h *keysHost) Call(_ context.Context, fn string, args ...any) (any, error) {
	if fn == "goda_term#ui#terminal#_send" {
		h.keys += args[2].(string)
	}
	return nil, nil
}
func (*keysHost) Cmd(context.Context, string) error { return nil }

// The name of a directory is not a command of the shell.
func TestCdQuotes(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("no sh")
	}
	root := t.TempDir()
	cd := func(name string) (string, error) {
		dir := filepath.Join(root, name)
		if err := os.Mkdir(dir, 0o755); err != nil {
			t.Fatal(err)
		}
		h := &keysHost{}
		err := new(instance).cd(t.Context(), h, dir)
		return h.keys, err
	}
	for _, name := range []string{"a b", "it's", "'; touch pwned; '", "$(touch pwned)`touch pwned`"} {
		keys, err := cd(name)
		if err != nil {
			t.Fatal(err)
		}
		line := strings.TrimSuffix(strings.TrimPrefix(keys, "\x15"), "\r")
		cmd := exec.Command("sh", "-c", line+"\npwd")
		cmd.Dir = root
		out, err := cmd.CombinedOutput()
		if got := strings.TrimSuffix(string(out), "\n"); err != nil || filepath.Base(got) != name {
			t.Errorf("%q: the shell is in %q (%v)", name, got, err)
		}
		if _, err := os.Stat(filepath.Join(root, "pwned")); err == nil {
			t.Fatalf("%q: a command runs: %s", name, line)
		}
	}
	for _, name := range []string{"a\nb", "a\rb", "a\x03b"} {
		if keys, err := cd(name); err == nil || keys != "" {
			t.Errorf("%q: sent %q %v", name, keys, err)
		}
	}
}
