//go:build !linux && !darwin

package shim

import (
	"fmt"
	"os"
)

// Supported: the shim runs on this system (not yet on MS-Windows: the
// command runs in the terminal of the editor itself).
func Supported() bool { return false }

// Run is not supported here.
func Run([]string) int {
	fmt.Fprintln(os.Stderr, "goda-term: the shim is not supported on this system")
	return 127
}
