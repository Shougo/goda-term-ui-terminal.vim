package terminal

import (
	"testing"

	"github.com/Shougo/goda-term.vim/term"
)

func TestIntegration(t *testing.T) {
	for _, tt := range []struct {
		p    Params
		want string
	}{
		{Params{Command: []string{"zsh"}, ShellIntegration: true}, "zsh"},
		{Params{Command: []string{"/usr/bin/zsh", "-l"}, ShellIntegration: true}, "zsh"},
		{Params{Command: []string{"zsh"}}, ""},
		{Params{Command: []string{"bash"}, ShellIntegration: true}, ""},
		{Params{ShellIntegration: true}, ""},
	} {
		if got := integration(tt.p); got != tt.want {
			t.Errorf("integration(%v) = %q, want %q", tt.p, got, tt.want)
		}
	}
}

func TestNewParams(t *testing.T) {
	in := New(Params{
		Command:          []string{"zsh"},
		Images:           new(false),
		ExtraTermOptions: map[string]any{"term_finish": "close"},
	}).New().(*instance)
	p, err := in.params(term.Args{Params: term.Params{
		"split":            "vertical",
		"extraTermOptions": map[string]any{"env": "x"},
	}})
	if err != nil {
		t.Fatal(err)
	}
	// The zero fields are the defaults.
	if p.Split != "vertical" || *p.Images || !*p.Shim || !*p.PasswordPrompt ||
		len(p.Command) != 1 || p.WinWidth != 80 || len(p.ExtraTermOptions) != 2 {
		t.Errorf("params %+v", p)
	}
	// The uiParams of a session do not change those of New.
	if len(in.p.ExtraTermOptions) != 1 {
		t.Errorf("New's params changed: %v", in.p.ExtraTermOptions)
	}
}
