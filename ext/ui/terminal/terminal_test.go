package terminal

import "testing"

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
