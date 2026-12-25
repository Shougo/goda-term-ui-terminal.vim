// Package terminal is the UI "terminal": a terminal job of Vim or Neovim, as
// ddt-ui-terminal.
package terminal

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"sync"
	"unicode"

	"github.com/Shougo/goda.vim/sdk"

	"github.com/Shougo/goda-term.vim/term"
)

// Params are the params of the UI.
type Params struct {
	// Command is the job (required).
	Command []string `json:"command"`
	// Cwd is its directory (default: the current directory).
	Cwd string `json:"cwd"`
	// ExtraTermOptions are more options of term_start() (Vim) or jobstart()
	// (Neovim).
	ExtraTermOptions map[string]any `json:"extraTermOptions"`
	// FloatingBorder is the border of a floating window (Neovim).
	FloatingBorder any `json:"floatingBorder"`
	// Images: the images of the kitty graphics protocol that the job
	// shows are shown, in the shim (|goda-term-ui-terminal-images|).
	Images *bool `json:"images"`
	// Shim: the job runs in a shim of the binary, in a pseudo terminal of
	// its own (Linux, macOS; |goda-term-ui-terminal-shim|).
	Shim *bool `json:"shim"`
	// ShellIntegration loads the shell integration of the command line
	// (|goda-term-ui-terminal-command-line|) into the shell of Command:
	// zsh.
	ShellIntegration bool `json:"shellIntegration"`
	// PasswordPrompt: a password that the job reads is asked with
	// inputsecret() (in the shim, |goda-term-ui-terminal-password|).
	PasswordPrompt *bool `json:"passwordPrompt"`
	// PromptPattern is the prompt of the job (a Vim regexp): nextPrompt,
	// executeLine, ... need it.
	PromptPattern string `json:"promptPattern"`
	// Split is how the window opens: "" (the current window),
	// "horizontal", "vertical", "farleft", "farright", "floating".
	Split string `json:"split"`
	// StartInsert enters Terminal-Job mode (Neovim; Vim always does).
	StartInsert bool `json:"startInsert"`
	WinCol      int  `json:"winCol"`
	WinHeight   int  `json:"winHeight"`
	WinRow      int  `json:"winRow"`
	WinWidth    int  `json:"winWidth"`
}

// DefaultParams are those of ddt-ui-terminal.
func DefaultParams() Params {
	return Params{
		Command:          []string{},
		ExtraTermOptions: map[string]any{},
		FloatingBorder:   "",
		Images:           new(true),
		Shim:             new(true),
		PasswordPrompt:   new(true),
		WinCol:           50,
		WinHeight:        15,
		WinRow:           20,
		WinWidth:         80,
	}
}

type ui struct{ p Params }

// New returns the UI with p, its params in the binary, over DefaultParams
// (the zero fields of p are the defaults): the uiParams of the options go
// over them.
func New(p Params) term.UI {
	v, def := reflect.ValueOf(&p).Elem(), reflect.ValueOf(DefaultParams())
	for i := range v.NumField() {
		if f := v.Field(i); f.IsZero() {
			f.Set(def.Field(i))
		}
	}
	return ui{p}
}

func (ui) Name() string { return "terminal" }

func (u ui) New() term.Instance { return &instance{p: u.p, bufnr: -1, jobid: -1, pid: -1} }

type instance struct {
	// p are the params of New.
	p                 Params
	mu                sync.Mutex
	bufnr, jobid, pid int
}

func (t *instance) state() (bufnr, jobid, pid int) {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.bufnr, t.jobid, t.pid
}

func (t *instance) params(a term.Args) (Params, error) {
	// A copy of those of New: the uiParams go over their maps.
	b, err := json.Marshal(t.p)
	if err != nil {
		return t.p, err
	}
	var p Params
	if err := json.Unmarshal(b, &p); err != nil {
		return t.p, err
	}
	return term.DecodeParams(a.Params, p)
}

// toInt is the integer of a number from the editor, -1 for another value.
func toInt(v any) int {
	if n, ok := sdk.Int(v); ok {
		return n
	}
	return -1
}

func isDir(p string) bool {
	st, err := os.Stat(p)
	return err == nil && st.IsDir()
}

func (t *instance) Redraw(ctx context.Context, h sdk.Host, a term.Args) error {
	p, err := t.params(a)
	if err != nil {
		return err
	}
	cwd := p.Cwd
	if cwd == "" {
		cwd = a.Context.Cwd
	}
	if !isDir(cwd) {
		// (expand() runs a command in backquotes, and matches "[x]": not
		// for a directory that is there.)
		if v, err := h.Call(ctx, "expand", cwd); err == nil {
			cwd, _ = v.(string)
		}
	}
	if !isDir(cwd) {
		v, err := h.Call(ctx, "confirm", cwd+" is not a directory.  Create?", "&Yes\n&No\n&Cancel")
		if err != nil || toInt(v) != 1 {
			return err
		}
		if err := os.MkdirAll(cwd, 0o755); err != nil {
			return err
		}
	}
	bufnr, _, pid := t.state()
	exists := false
	if bufnr > 0 {
		v, err := h.Call(ctx, "bufexists", bufnr)
		if err != nil {
			return err
		}
		exists = toInt(v) == 1
	}
	if exists {
		if _, err := h.Call(ctx, "goda_term#ui#terminal#_switch", p, bufnr); err != nil {
			return err
		}
		// The job went elsewhere: back to the directory of the start.
		line, _ := h.Call(ctx, "goda_term#ui#terminal#_command_line", p.PromptPattern, "$")
		v, err := h.Call(ctx, "goda_term#ui#terminal#_get_cwd", pid, line, bufnr)
		if err != nil {
			return err
		}
		if c, _ := v.(string); c != "" && c != cwd {
			if err := t.cd(ctx, h, cwd); err != nil {
				return err
			}
		}
	} else {
		if len(p.Command) == 0 {
			return fmt.Errorf("goda-term: the param \"command\" of the ui terminal is not set")
		}
		v, err := h.Call(ctx, "goda_term#ui#terminal#_new", withShim(ctx, h, p), cwd,
			integration(p))
		if err != nil {
			return err
		}
		var st struct{ Bufnr, Jobid, Pid int }
		if err := sdk.Decode(v, &st); err != nil {
			return err
		}
		t.mu.Lock()
		t.bufnr, t.jobid, t.pid = st.Bufnr, st.Jobid, st.Pid
		bufnr = st.Bufnr
		t.mu.Unlock()
	}
	_, err = h.Call(ctx, "goda_term#ui#_init_variables", a.Options.Name, "terminal", bufnr, cwd)
	return err
}

// current reports whether the current buffer is the UI's.
func (t *instance) current(ctx context.Context, h sdk.Host) (bool, error) {
	bufnr, _, _ := t.state()
	v, err := h.Call(ctx, "bufnr", "%")
	return err == nil && toInt(v) == bufnr, err
}

func (t *instance) GetInput(ctx context.Context, h sdk.Host, a term.Args) (string, error) {
	p, err := t.params(a)
	if err != nil {
		return "", err
	}
	if ok, err := t.current(ctx, h); err != nil || !ok || p.PromptPattern == "" {
		return "", err
	}
	v, err := h.Call(ctx, "goda_term#ui#terminal#_input", p.PromptPattern)
	s, _ := v.(string)
	return s, err
}

func (t *instance) send(ctx context.Context, h sdk.Host, keys string) error {
	bufnr, jobid, _ := t.state()
	_, err := h.Call(ctx, "goda_term#ui#terminal#_send", bufnr, jobid, keys)
	return err
}

func (t *instance) redraw(ctx context.Context, h sdk.Host) error {
	bufnr, _, _ := t.state()
	_, err := h.Call(ctx, "goda_term#ui#terminal#_redraw", bufnr)
	return err
}

func (t *instance) cd(ctx context.Context, h sdk.Host, dir string) error {
	if !isDir(dir) {
		return nil
	}
	if strings.ContainsFunc(dir, unicode.IsControl) {
		// The shell takes it for a key, as the end of the line.
		return fmt.Errorf("goda-term: a control character in the directory: %q", dir)
	}
	cmd := "\x15cd '" + strings.ReplaceAll(dir, "'", `'\''`) + "'\r"
	if runtime.GOOS == "windows" {
		// /d: on another drive too.
		cmd = "cd /d \"" + dir + "\"\r"
	}
	if err := t.send(ctx, h, cmd); err != nil {
		return err
	}
	if err := t.redraw(ctx, h); err != nil {
		return err
	}
	return h.Cmd(ctx, "let t:goda_term_ui_last_directory = "+vimString(dir))
}

// integration is the shell integration to load into the shell of p
// (ShellIntegration): "zsh", or "".
func integration(p Params) string {
	if !p.ShellIntegration || len(p.Command) == 0 {
		return ""
	}
	name := strings.TrimSuffix(filepath.Base(p.Command[0]), ".exe")
	if name == "zsh" {
		return name
	}
	return ""
}

func vimString(s string) string {
	out := []byte{'\''}
	for i := 0; i < len(s); i++ {
		if s[i] == '\'' {
			out = append(out, '\'')
		}
		out = append(out, s[i])
	}
	return string(append(out, '\''))
}

func str(p term.Params, key string) string {
	s, _ := p[key].(string)
	return s
}

// commandLine is the command line of the cursor, if the UI's buffer and
// its prompt pattern are those of the cursor.
func (t *instance) commandLine(ctx context.Context, h sdk.Host, p Params) (string, bool, error) {
	if ok, err := t.current(ctx, h); err != nil || !ok || p.PromptPattern == "" {
		return "", false, err
	}
	v, err := h.Call(ctx, "goda_term#ui#terminal#_command_line", p.PromptPattern)
	s, _ := v.(string)
	return s, err == nil, err
}

func (t *instance) Actions() map[string]term.Action {
	withParams := func(f func(context.Context, sdk.Host, Params, term.Params) error) term.Action {
		return func(ctx context.Context, h sdk.Host, a term.Args, ap term.Params) error {
			p, err := t.params(a)
			if err != nil {
				return err
			}
			return f(ctx, h, p, ap)
		}
	}
	// The prompts said by OSC 133, or else those of the prompt pattern.
	search := func(flags string) term.Action {
		return withParams(func(ctx context.Context, h sdk.Host, p Params, _ term.Params) error {
			if ok, err := t.current(ctx, h); err != nil || !ok {
				return err
			}
			_, err := h.Call(ctx, "goda_term#ui#terminal#_search_prompt", p.PromptPattern, flags)
			return err
		})
	}
	return map[string]term.Action{
		// cd {directory}: the job goes there.
		"cd": func(ctx context.Context, h sdk.Host, _ term.Args, ap term.Params) error {
			if ok, err := t.current(ctx, h); err != nil || !ok {
				return err
			}
			return t.cd(ctx, h, str(ap, "directory"))
		},
		// executeLine: the command line of the cursor, executed.
		"executeLine": withParams(func(ctx context.Context, h sdk.Host, p Params, _ term.Params) error {
			line, ok, err := t.commandLine(ctx, h, p)
			if err != nil || !ok {
				return err
			}
			return t.send(ctx, h, line+"\r")
		}),
		// insert {str}: typed in the job.
		"insert": func(ctx context.Context, h sdk.Host, _ term.Args, ap term.Params) error {
			return t.send(ctx, h, str(ap, "str"))
		},
		"nextPrompt":     search("Wn"),
		"previousPrompt": search("bWn"),
		// pastePrompt: the command line of the cursor, typed in the job.
		"pastePrompt": withParams(func(ctx context.Context, h sdk.Host, p Params, _ term.Params) error {
			line, ok, err := t.commandLine(ctx, h, p)
			if err != nil || !ok {
				return err
			}
			return t.send(ctx, h, line)
		}),
		"redraw": func(ctx context.Context, h sdk.Host, _ term.Args, _ term.Params) error {
			if ok, err := t.current(ctx, h); err != nil || !ok {
				return err
			}
			return t.redraw(ctx, h)
		},
		// send {str}: typed in the job, and executed.
		"send": func(ctx context.Context, h sdk.Host, _ term.Args, ap term.Params) error {
			if err := t.send(ctx, h, str(ap, "str")+"\r"); err != nil {
				return err
			}
			return t.redraw(ctx, h)
		},
		// setCommandLine {str}: typed in the job.
		"setCommandLine": func(ctx context.Context, h sdk.Host, _ term.Args, ap term.Params) error {
			if err := t.send(ctx, h, str(ap, "str")); err != nil {
				return err
			}
			return t.redraw(ctx, h)
		},
	}
}
