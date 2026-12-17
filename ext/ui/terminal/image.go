package terminal

import (
	"context"
	"fmt"
	"maps"
	"os"

	"github.com/Shougo/goda.vim/sdk"

	"github.com/Shougo/goda-term-ui-terminal.vim/internal/shim"
)

// The hidden mode of the binary: with the environment of the shim
// (shim.EnvEditor), it is the shim of the command of its arguments, not
// goda-term. The binary of the user imports this package, so that the UI
// starts its job in the binary itself (withShim).
func init() {
	if os.Getenv(shim.EnvEditor) != "" && len(os.Args) > 1 {
		os.Exit(shim.Run(os.Args[1:]))
	}
}

// shimInfo is the editor of the shim (goda_term#ui#terminal#_shim_info()),
// and the size of a cell when it shows the images of the job (Cell empty:
// it does not).
type shimInfo struct {
	Editor string
	Cell   []int
}

// withShim is p with its command in the shim (the binary, then the
// command), unless the param shim is false or the shim does not run here.
// The images are shown in it when the editor shows them and the param
// images is true.
func withShim(ctx context.Context, h sdk.Host, p Params) Params {
	if p.Shim == nil || !*p.Shim || !shim.Supported() {
		return p
	}
	v, err := h.Call(ctx, "goda_term#ui#terminal#_shim_info")
	if err != nil {
		return p
	}
	var info shimInfo
	if err := sdk.Decode(v, &info); err != nil || info.Editor == "" {
		return p
	}
	exe, err := os.Executable()
	if err != nil {
		return p
	}
	p.Command = append([]string{exe}, p.Command...)
	opts := maps.Clone(p.ExtraTermOptions)
	if opts == nil {
		opts = map[string]any{}
	}
	env := map[string]any{}
	if e, ok := opts["env"].(map[string]any); ok {
		maps.Copy(env, e)
	}
	env[shim.EnvEditor] = info.Editor
	if p.Images != nil && *p.Images && len(info.Cell) == 2 {
		env[shim.EnvCell] = fmt.Sprintf("%dx%d", info.Cell[0], info.Cell[1])
	}
	opts["env"] = env
	p.ExtraTermOptions = opts
	return p
}
