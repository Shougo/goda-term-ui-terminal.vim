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

// imageInfo is how the editor shows the images of the job
// (goda_term#ui#terminal#_image_info()): Editor "" for none.
type imageInfo struct {
	Editor string
	Cell   []int
}

// withShim is p with its command in the shim, when the editor shows
// images: the binary, then the command.
func withShim(ctx context.Context, h sdk.Host, p Params) Params {
	if p.Images == nil || !*p.Images || !shim.Supported() {
		return p
	}
	v, err := h.Call(ctx, "goda_term#ui#terminal#_image_info")
	if err != nil {
		return p
	}
	var info imageInfo
	if err := sdk.Decode(v, &info); err != nil || info.Editor == "" || len(info.Cell) != 2 {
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
	env[shim.EnvCell] = fmt.Sprintf("%dx%d", info.Cell[0], info.Cell[1])
	opts["env"] = env
	p.ExtraTermOptions = opts
	return p
}
