" The end-to-end scenario of the command line (zsh and its shell
" integration): |goda-term-ui-terminal-command-line|.  Failures go to
" $GODA_TERM_RESULT; it says "ok" at the end.

set nocompatible
set encoding=utf-8
set nomore
let s:errors = []

execute 'set runtimepath^=' . fnameescape($GODA_VIM_DIR)
execute 'set runtimepath^=' . fnameescape($GODA_TERM_DIR)
execute 'set runtimepath^=' . fnameescape($GODA_TERM_UI_DIR)
let g:goda_term#binary = $GODA_TERM_BINARY
let $EDITOR = ''

function! s:check(name, got, want) abort
  if a:got !=# a:want
    call add(s:errors, printf('%s: got %s, want %s', a:name, string(a:got), string(a:want)))
  endif
endfunction

" The lines of the screen of the terminal.
function! s:lines() abort
  if has('nvim')
    return getbufline(s:buf, 1, '$')
  endif
  return map(range(1, term_getsize(s:buf)[0]), {_, r -> term_getline(s:buf, r)})
endfunction

" Wait for {cond} (an expression), 5 seconds at most.
function! s:wait(cond) abort
  for _ in range(250)
    if eval(a:cond)
      return v:true
    endif
    if !has('nvim')
      call term_wait(s:buf, 10)
    endif
    " (And the timers.)
    sleep 10m
  endfor
  call add(s:errors, 'timed out: ' . a:cond . ' ' . string(s:lines()))
  return v:false
endfunction

function! s:send(keys) abort
  if has('nvim')
    call chansend(getbufvar(s:buf, '&channel'), a:keys)
  else
    call term_sendkeys(s:buf, a:keys)
  endif
endfunction

" Normal mode in the terminal, its buffer as its screen is (Vim).
function! s:normal() abort
  if has('nvim')
    stopinsert
  else
    call feedkeys("\<C-\>\<C-n>", 'xt')
  endif
endfunction

" The cursor on {pattern} in the last prompt.
function! s:cursor(pattern) abort
  call cursor(line('$'), 1)
  call cursor(search('^% ', 'bcW'), 1)
  call search(a:pattern, 'c', line('.'))
endfunction

function! s:scenario() abort
  " The user's ZDOTDIR is read: its .zshrc.
  let zdotdir = tempname()
  call mkdir(zdotdir, 'p')
  call writefile(["PS1='%% '", 'PROMPT_EOL_MARK=', 'bindkey -v'],
        \ zdotdir . '/.zshrc')
  let $ZDOTDIR = zdotdir
  call goda_term#start(#{name: 'zsh', ui: 'terminal', uiParams: #{terminal: #{
        \ command: ['zsh'], shellIntegration: v:true, promptPattern: '% ',
        \ }}})
  let s:buf = bufnr('%')
  let s:st = b:goda_term_ui_terminal_shell
  if !s:wait('s:st.ready && s:st.prompt')
    return
  endif
  call s:check('$GODA_TERM_IO', isdirectory(s:st.io), v:true)

  " <Esc>: Normal mode at the prompt, the job's while a command runs.
  call s:check('escape at the prompt',
        \ goda_term#ui#terminal#command_line#escape(), "\<C-\>\<C-n>")

  " i: the cursor of the shell goes to that of the editor.
  call s:send('echo hello world')
  call s:wait('!empty(filter(s:lines(), {_, l -> l =~# "world"}))')
  call s:normal()
  call s:cursor('world')
  call goda_term#ui#terminal#command_line#insert('i')
  " (The key "i" of Terminal-Job mode.)
  call feedkeys('', 'x')
  call s:send("X\r")
  call s:wait('!empty(filter(s:lines(), {_, l -> l ==# "hello Xworld"}))')
  call s:wait('s:st.prompt')

  " d: the command line in a window, "dw" there, executed by <CR>.
  call s:send('echo foo bar baz')
  call s:wait('!empty(filter(s:lines(), {_, l -> l =~# "baz"}))')
  call s:normal()
  call s:cursor('bar')
  nnoremap <buffer> d <Cmd>call goda_term#ui#terminal#command_line#edit('d')<CR>
  call feedkeys("dw\<CR>", 'xt')
  call s:check('back in the terminal', bufnr('%'), s:buf)
  call s:wait('!empty(filter(s:lines(), {_, l -> l ==# "foo baz"}))')
  call s:wait('s:st.prompt')

  " c: Insert mode in the window: the text goes to the shell, its Insert
  " mode goes on in the terminal.
  call s:send('echo one two')
  call s:wait('!empty(filter(s:lines(), {_, l -> l =~# "two"}))')
  call s:normal()
  call s:cursor('two')
  nnoremap <buffer> c <Cmd>call goda_term#ui#terminal#command_line#edit('c')<CR>
  let size = has('nvim') ? [] : term_getsize(s:buf)
  call feedkeys('ciwthree', 'xt')
  " The window below (Vim): the terminal keeps its size.
  if !has('nvim')
    call s:check('window below', [winnr('$'), getline(1),
          \ term_getsize(s:buf)], [2, 'echo one three', size])
  endif
  call s:wait('winnr("$") == 1')
  call s:send("\r")
  call s:wait('!empty(filter(s:lines(), {_, l -> l ==# "one three"}))')
  call s:wait('s:st.prompt')

  " Outside the command line: the key as it is.
  call s:normal()
  call cursor(1, 1)
  try
    call goda_term#ui#terminal#command_line#edit('x')
    call feedkeys('', 'xt')
    call add(s:errors, 'outside: no error')
  catch /E21:/
  endtry
  call s:check('outside', [bufnr('%'), winnr('$')], [s:buf, 1])

  " A command runs: <Esc> is its.
  call s:send("sleep 2\r")
  call s:wait('!s:st.prompt')
  call s:check('escape while a command runs',
        \ goda_term#ui#terminal#command_line#escape(), "\<Esc>")
endfunction

try
  call s:scenario()
catch
  call add(s:errors, v:throwpoint . ': ' . v:exception)
endtry
call s:check('log', goda#log(), [])
call writefile(s:errors + (empty(s:errors) ? ['ok'] : []) + goda#log(), $GODA_TERM_RESULT)
call goda#stop()
qall!
