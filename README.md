# goda-term-ui-terminal.vim

The UI `terminal` of
[goda-term.vim](https://github.com/Shougo/goda-term.vim): a terminal job of
Vim or Neovim (ddt-ui-terminal), with the images of the kitty graphics
protocol that the job shows (Linux and macOS: see
`:help goda-term-ui-terminal-images`), and the command line of zsh edited in
Normal mode (see `:help goda-term-ui-terminal-command-line`).

## Requirements

- [goda-term.vim](https://github.com/Shougo/goda-term.vim)

## Usage

Add it to the configuration of goda-term.vim:

```go
import "github.com/Shougo/goda-term-ui-terminal.vim/ext/ui/terminal"

b.AddUI(terminal.New(terminal.Params{}))
```

The params given to New are those of the binary, over the defaults (a zero
field is the default); the uiParams of the options go over them:

```go
b.AddUI(terminal.New(terminal.Params{
	Command:          []string{"zsh"},
	ShellIntegration: true,
	Images:           new(false),
}))
```

Then:

```vim
nnoremap [Space]t <Cmd>call goda_term#start(#{
      \   name: t:->get('goda_term_ui_terminal_last_name',
      \                 'terminal-' .. win_getid()),
      \   ui: 'terminal',
      \ })<CR>
```

See `:help goda-term-ui-terminal`.
