// Package e2e runs the UI terminal in a real Vim and Neovim: the scenario
// testdata/test.vim, with the binary of testbin.
package e2e

import (
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/Shougo/goda.vim/sdk/e2etest"
)

// setup builds the binary and returns the environment of the scenario.
func setup(t *testing.T) []string {
	t.Helper()
	return setupBinary(t, "./testbin")
}

// setupBinary builds the binary of pkg and returns the environment of a
// scenario.
func setupBinary(t *testing.T, pkg string) []string {
	t.Helper()
	dir := t.TempDir()
	bin := e2etest.Build(t, "goda-term", pkg)
	root, err := filepath.Abs("..")
	if err != nil {
		t.Fatal(err)
	}
	return append(e2etest.Environ(),
		// The Vim script of goda.vim and goda-term.vim: the modules this
		// module requires.
		"GODA_VIM_DIR="+e2etest.ModuleDir(t, "github.com/Shougo/goda.vim"),
		"GODA_TERM_DIR="+e2etest.ModuleDir(t, "github.com/Shougo/goda-term.vim"),
		"GODA_TERM_UI_DIR="+root,
		"GODA_TERM_BINARY="+bin,
		"GODA_TERM_RESULT="+filepath.Join(dir, "result"),
	)
}

func run(t *testing.T, env []string, name string, args ...string) {
	t.Helper()
	e2etest.Run(t, env, "GODA_TERM_RESULT", name, args...)
}

func script(t *testing.T) string {
	t.Helper()
	return scenario(t, "test.vim")
}

// scenario is the path of the scenario {name} in testdata.
func scenario(t *testing.T, name string) string {
	t.Helper()
	p, err := filepath.Abs(filepath.Join("testdata", name))
	if err != nil {
		t.Fatal(err)
	}
	return p
}

func TestVim(t *testing.T) {
	vim := e2etest.Editor(t, "GODA_VIM", "vim")
	env := setup(t)
	run(t, env, vim, "-N", "-u", "NONE", "-i", "NONE", "-n", "--not-a-term",
		"-S", script(t))
}

func TestNeovim(t *testing.T) {
	nvim := e2etest.Editor(t, "GODA_NVIM", "nvim")
	env := setup(t)
	// A terminal job of the headless Neovim of MS-Windows gets no output
	// (issue #1): a UI is attached there ($GODA_TERM_NVIM_UI elsewhere).
	if runtime.GOOS == "windows" || os.Getenv("GODA_TERM_NVIM_UI") != "" {
		run(t, env, uiAttach(t), nvim, script(t))
		return
	}
	run(t, env, nvim, "--headless", "--clean", "-n", "-S", script(t))
}

// zsh skips the test without zsh: the command line needs its integration.
func zsh(t *testing.T) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("no zsh on MS-Windows")
	}
	if _, err := exec.LookPath("zsh"); err != nil {
		t.Skip("no zsh")
	}
}

func TestVimCommandLine(t *testing.T) {
	vim := e2etest.Editor(t, "GODA_VIM", "vim")
	zsh(t)
	env := setup(t)
	run(t, env, vim, "-N", "-u", "NONE", "-i", "NONE", "-n", "--not-a-term",
		"-S", scenario(t, "command_line.vim"))
}

func TestNeovimCommandLine(t *testing.T) {
	nvim := e2etest.Editor(t, "GODA_NVIM", "nvim")
	zsh(t)
	env := setup(t)
	run(t, env, nvim, "--headless", "--clean", "-n", "-S",
		scenario(t, "command_line.vim"))
}

// uiAttach builds the command uiattach (a module of its own: its
// dependency is not that of goda-term).
func uiAttach(t *testing.T) string {
	t.Helper()
	bin := filepath.Join(t.TempDir(), "uiattach")
	if runtime.GOOS == "windows" {
		bin += ".exe"
	}
	cmd := exec.Command("go", "build", "-o", bin, ".")
	cmd.Dir = "uiattach"
	if out, err := cmd.CombinedOutput(); err != nil {
		t.Fatalf("go build uiattach: %v\n%s", err, out)
	}
	return bin
}
