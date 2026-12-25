" The command line of the shell in a terminal, edited as a text of the
" editor (|goda-term-ui-terminal-command-line|): the shell integration
" (shell/goda_term.zsh) says where it is, and reads and replaces it.

augroup goda-term-ui-terminal-command-line
  autocmd!
augroup END

" The state of the terminal {bufnr}, in b:goda_term_ui_terminal_shell:
"   io: the directory of the files of the command line ($GODA_TERM_IO)
"   ready: the shell integration is there
"   prompt: the shell waits for the command line (OSC 133 B, until A or C)
"   start: [row of the buffer, cell from 0]: where the command line starts
"   said: what the shell said last ("line", "applied")
function! goda_term#ui#terminal#command_line#_init(bufnr, io) abort
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_shell', #{
        \ io: a:io, ready: v:false, prompt: v:false, start: [], said: '',
        \ })
  execute 'autocmd goda-term-ui-terminal-command-line BufWipeout'
        \ '<buffer=' . a:bufnr . '>'
        \ 'call delete(' . string(a:io) . ', "rf")'
endfunction

" The shell of the terminal {bufnr} said {body}, its cursor at {cursor}
" ([row of the buffer, cell from 0]).
function! goda_term#ui#terminal#command_line#_said(bufnr, body, cursor) abort
  let st = getbufvar(a:bufnr, 'goda_term_ui_terminal_shell', {})
  if empty(st)
    return
  endif
  if a:body ==# '133;B'
    let st.prompt = v:true
    let st.start = a:cursor
  elseif a:body ==# '133;A' || a:body ==# '133;C'
    let st.prompt = v:false
  elseif a:body ==# 'goda-term-ready'
    let st.ready = v:true
  elseif a:body =~# '^goda-term-\%(line\|applied\)$'
    let st.said = a:body->matchstr('^goda-term-\zs.*')
  endif
endfunction

" For a mapping of <Esc> in Terminal-Job mode (an expression): Normal mode
" when the shell waits for the command line, otherwise <Esc> to the job.
function! goda_term#ui#terminal#command_line#escape() abort
  let st = get(b:, 'goda_term_ui_terminal_shell', {})
  return get(st, 'ready', v:false) && st.prompt ? "\<C-\>\<C-n>" : "\<Esc>"
endfunction

" For a mapping of {key} ("i", "a", "I" or "A") in Normal mode: the cursor
" of the shell goes to that of the editor (before it, after it, the start or
" the end of the command line), then Terminal-Job mode.
function! goda_term#ui#terminal#command_line#insert(key) abort
  let bufnr = bufnr('%')
  let line = s:query(bufnr)
  if line isnot v:null
    let first = split(line.text, "\n", 1)[0]
    let index = a:key ==# 'I' ? 0
          \ : a:key ==# 'A' ? strcharlen(first)
          \ : s:cursor_index(bufnr, first)
    if index >= 0
      if a:key ==# 'a' && index < strcharlen(first)
        let index += 1
      endif
      call s:apply(bufnr, '', index, '')
    endif
  endif
  call feedkeys(a:key, 'n')
endfunction

" For a mapping of {key} in Normal mode ("d", "c", "x", "p", ...): the
" command line in a window over it, the key typed there (with the count and
" the register).  Outside the command line, the key as it is.
function! goda_term#ui#terminal#command_line#edit(key) abort
  let keys = (v:register !=# '"' && v:register !=# '' ? '"' . v:register : '')
        \ . (v:count > 0 ? v:count : '') . a:key
  let bufnr = bufnr('%')
  let line = s:query(bufnr)
  let index = line is v:null ? -1
        \ : s:cursor_index(bufnr, split(line.text, "\n", 1)[0])
  if index < 0
    call feedkeys(keys, 'n')
    return
  endif
  call s:open(bufnr, line.text, index, keys)
endfunction

" The command line of the shell of the terminal {bufnr}: {text, cursor}
" (characters), or v:null when the shell does not wait for it.
function! s:query(bufnr) abort
  let st = getbufvar(a:bufnr, 'goda_term_ui_terminal_shell', {})
  if !get(st, 'ready', v:false) || !st.prompt || empty(st.start)
    return v:null
  endif
  let file = st.io . '/line'
  call delete(file)
  if !s:request(a:bufnr, st, "\e[23;6~", 'line')
    return v:null
  endif
  " The cursor, then the command line: its newlines kept.
  let lines = readfile(file, 'b')
  return empty(lines) ? v:null
        \ : #{cursor: str2nr(lines[0]), text: join(lines[1 :], "\n")}
endfunction

" Replace the command line of the shell of the terminal {bufnr} with {text}
" (when {flags} has "r"), its cursor at {index} (characters); executed when
" {flags} has "x".  Whether the shell did.
function! s:apply(bufnr, text, index, flags) abort
  let st = getbufvar(a:bufnr, 'goda_term_ui_terminal_shell', {})
  if !get(st, 'ready', v:false) || !st.prompt
    return v:false
  endif
  let file = st.io . '/apply'
  call writefile([a:index, a:flags] + split(a:text, "\n", 1), file . '.tmp', 'b')
  " (Whole, when the shell reads it.)
  call rename(file . '.tmp', file)
  return s:request(a:bufnr, st, "\e[24;6~", 'applied')
endfunction

" Send {key} to the shell of the terminal {bufnr}, and wait until it says
" {said} (1 second at most).
function! s:request(bufnr, st, key, said) abort
  let a:st.said = ''
  if has('nvim')
    call chansend(getbufvar(a:bufnr, '&channel'), a:key)
    return wait(1000, {-> a:st.said ==# a:said}, 5) == 0
  endif
  call term_sendkeys(a:bufnr, a:key)
  let start = reltime()
  while a:st.said !=# a:said
    if reltimefloat(reltime(start)) > 1.0
      return v:false
    endif
    call term_wait(a:bufnr, 5)
  endwhile
  return v:true
endfunction

" The width of the terminal {bufnr} in the current window.
function! s:columns(bufnr) abort
  return has('nvim')
        \ ? winwidth(0) - getwininfo(win_getid())[0].textoff
        \ : term_getsize(a:bufnr)[1]
endfunction

" The index (characters) in {first}, the first line of the command line, of
" the cursor of the current window; -1 outside the command line.  In the
" prompt: the start.
function! s:cursor_index(bufnr, first) abort
  let st = getbufvar(a:bufnr, 'goda_term_ui_terminal_shell', {})
  let [row, cell] = st.start
  let columns = s:columns(a:bufnr)
  let lnum = line('.')
  " The rows of the command line: it wraps.
  let last = row + (cell + strdisplaywidth(a:first)) / max([columns, 1])
  if lnum < row || lnum > last
    return -1
  endif
  let cells = (lnum - row) * columns
        \ + strdisplaywidth(strpart(getline('.'), 0, col('.') - 1)) - cell
  return s:char_index(a:first, cells)
endfunction

" The index (characters) of the character at the cell {cells} of {text}
" (its length beyond it).
function! s:char_index(text, cells) abort
  let width = 0
  let index = 0
  for c in split(a:text, '\zs')
    let width += strdisplaywidth(c, width)
    if a:cells < width
      return index
    endif
    let index += 1
  endfor
  return index
endfunction

" The [lnum, col] in {lines} of the index (characters) {index} of the lines
" joined with "\n".
function! s:position(lines, index) abort
  let index = a:index
  for lnum in range(1, len(a:lines))
    let line = a:lines[lnum - 1]
    let len = strcharlen(line)
    if index <= len || lnum == len(a:lines)
      return [lnum, byteidx(line, min([index, len])) + 1]
    endif
    let index -= len + 1
  endfor
  return [1, 1]
endfunction

" The index (characters) in {lines} joined with "\n" of [lnum, col].
function! s:index(lines, lnum, col) abort
  let index = 0
  for line in a:lines[: a:lnum - 1][: -2]
    let index += strcharlen(line) + 1
  endfor
  let line = a:lines[a:lnum - 1]
  return index + (a:col > len(line) ? strcharlen(line) : charidx(line, a:col - 1))
endfunction

" The rows of {lines} in a window of {width}.
function! s:height(lines, width) abort
  let rows = 0
  for line in a:lines
    let rows += max([1, (strdisplaywidth(line) + a:width - 1) / a:width])
  endfor
  return rows
endfunction

" Edit {text} of the terminal {bufnr} in a window over the command line (a
" floating window of Neovim), or below it (Vim: a popup window is not
" edited), the cursor at {index} (characters); then type {keys} there.
function! s:open(bufnr, text, index, keys) abort
  let st = getbufvar(a:bufnr, 'goda_term_ui_terminal_shell')
  let term_win = win_getid()
  let lines = split(a:text, "\n", 1)
  let ctx = #{bufnr: a:bufnr, term_win: term_win, done: v:false}
  if has('nvim')
    let buf = nvim_create_buf(v:false, v:true)
    call setbufvar(buf, '&bufhidden', 'wipe')
    " Not undone: "u" does not empty it.
    call setbufvar(buf, '&undolevels', -1)
    call nvim_buf_set_lines(buf, 0, -1, v:false, lines)
    call setbufvar(buf, '&undolevels', -123456)
    let width = s:columns(a:bufnr)
    let col = min([st.start[1], max([0, width - 20])])
    let ctx.width = width - col
    let ctx.win = nvim_open_win(buf, v:true, #{
          \ relative: 'win', win: term_win, bufpos: [st.start[0] - 1, 0],
          \ row: 0, col: col, width: ctx.width,
          \ height: s:height(lines, ctx.width), style: 'minimal',
          \ zindex: get(nvim_win_get_config(term_win), 'zindex', 50) + 1,
          \ })
    let &l:wrap = v:true
    let &l:winhighlight = 'NormalFloat:Normal'
  else
    " The terminal keeps its size while its window is smaller.
    let ctx.termwinsize = &l:termwinsize
    let &l:termwinsize = join(term_getsize(a:bufnr), 'x')
    let ctx.width = winwidth(0)
    execute 'belowright' s:height(lines, ctx.width) 'new'
    setlocal buftype=nofile bufhidden=wipe noswapfile nobuflisted wrap
    setlocal undolevels=-1
    call setline(1, lines)
    setlocal undolevels=-123456
    let buf = bufnr('%')
    let ctx.win = win_getid()
  endif
  call setbufvar(buf, 'goda_term_ui_terminal_edit', ctx)
  call cursor(s:position(lines, a:index))

  let finish = 'goda_term#ui#terminal#command_line#_finish(' . buf . ', '
  execute 'autocmd goda-term-ui-terminal-command-line InsertEnter'
        \ '<buffer=' . buf . '>'
        \ 'call timer_start(0, {-> ' . finish . '"insert")})'
  execute 'autocmd goda-term-ui-terminal-command-line WinLeave'
        \ '<buffer=' . buf . '>'
        \ 'call' finish . '"leave")'
  execute 'autocmd goda-term-ui-terminal-command-line TextChanged,TextChangedI'
        \ '<buffer=' . buf . '>'
        \ 'call goda_term#ui#terminal#command_line#_resize(' . buf . ')'
  for [key, how] in [['<CR>', 'execute'], ['<Esc>', 'normal'], ['<C-c>', 'discard']]
    execute 'nnoremap <buffer><nowait>' key
          \ '<Cmd>call' finish . string(how) . ')<CR>'
  endfor
  " Before the keys typed meanwhile (the motion after an operator).
  call feedkeys(a:keys, 'in')
endfunction

function! goda_term#ui#terminal#command_line#_resize(buf) abort
  let ctx = getbufvar(a:buf, 'goda_term_ui_terminal_edit', {})
  if empty(ctx) || ctx.done || !win_id2win(ctx.win)
    return
  endif
  let height = s:height(getbufline(a:buf, 1, '$'), ctx.width)
  if has('nvim')
    call nvim_win_set_config(ctx.win, #{height: height})
  else
    call win_execute(ctx.win, 'resize ' . height)
  endif
endfunction

" The edit in the window of the buffer {buf} ends {how}:
"   insert: the text goes to the shell, then Terminal-Job mode there
"   normal: the text goes to the shell, then Normal mode in the terminal
"   execute: the text goes to the shell, executed
"   leave: the text goes to the shell (another window was entered)
"   discard: the command line of the shell stays
function! goda_term#ui#terminal#command_line#_finish(buf, how) abort
  let ctx = getbufvar(a:buf, 'goda_term_ui_terminal_edit', {})
  if empty(ctx) || ctx.done
    return
  endif
  let lines = getbufline(a:buf, 1, '$')
  let [lnum, col] = getcurpos(ctx.win)[1 : 2]
  " The cursor in the terminal: the cells before it, in the first line.
  let ctx.cells = lnum == 1 ? strdisplaywidth(strpart(lines[0], 0, col - 1)) : -1
  if a:how !=# 'discard'
    if !s:apply(ctx.bufnr, join(lines, "\n"), s:index(lines, lnum, col),
          \ a:how ==# 'execute' ? 'rx' : 'r')
      call s:warn('the shell did not take the command line'
            \ . ' (<C-c>: it is discarded)')
      if a:how ==# 'insert'
        stopinsert
      endif
      return
    endif
  endif
  let ctx.done = v:true
  if a:how ==# 'leave'
    " (Not while WinLeave.)
    call timer_start(0, {-> s:close(ctx, a:how)})
  else
    call s:close(ctx, a:how)
  endif
endfunction

function! s:close(ctx, how) abort
  if a:how !=# 'leave'
    call win_gotoid(a:ctx.term_win)
  endif
  " (Maybe in another tab page: left by :tabnext.)
  if win_id2tabwin(a:ctx.win)[0]
    if has('nvim')
      call nvim_win_close(a:ctx.win, v:true)
    else
      call win_execute(a:ctx.win, 'close!')
    endif
  endif
  if !has('nvim')
    call setwinvar(a:ctx.term_win, '&termwinsize', a:ctx.termwinsize)
  endif
  if a:how ==# 'insert' || a:how ==# 'execute'
    if mode() ==# 'i'
      stopinsert
    endif
    call feedkeys('i', 'n')
  elseif (a:how ==# 'normal' || a:how ==# 'discard') && a:ctx.cells >= 0
    if !has('nvim')
      " Vim shows the command line of the shell in Terminal-Job mode.
      call goda_term#ui#terminal#_redraw(a:ctx.bufnr)
    endif
    call s:pin(a:ctx.bufnr, a:ctx.term_win, a:ctx.cells)
  endif
endfunction

" The cursor of the window {winid} of the terminal {bufnr} at {cells} from
" the start of the command line, in Normal mode: again for a moment, as the
" shell draws its command line again (Vim: and goes back to the cursor of
" the job when it is redrawn).
function! s:pin(bufnr, winid, cells) abort
  let st = getbufvar(a:bufnr, 'goda_term_ui_terminal_shell', {})
  if empty(get(st, 'start', []))
    return
  endif
  let columns = s:columns(a:bufnr)
  let total = st.start[1] + a:cells
  let pin = #{bufnr: a:bufnr, winid: a:winid,
        \ lnum: st.start[0] + total / columns, cell: total % columns}
  call s:set_pin(pin)
  let pin.timer = timer_start(20, {t -> s:set_pin(pin)}, #{repeat: 25})
endfunction

function! s:set_pin(pin) abort
  if winbufnr(a:pin.winid) != a:pin.bufnr || mode() !=# 'n'
        \ || win_getid() != a:pin.winid
    return
  endif
  let line = get(getbufline(a:pin.bufnr, a:pin.lnum), 0, '')
  let col = s:cell_to_byte(line, a:pin.cell)
  if [line('.'), col('.')] != [a:pin.lnum, col + 1]
    call cursor(a:pin.lnum, col + 1)
  endif
endfunction

" The byte index of the cell {cell} (from 0) in {line}.
function! s:cell_to_byte(line, cell) abort
  let width = 0
  let byte = 0
  for c in split(a:line, '\zs')
    if width >= a:cell
      return byte
    endif
    let width += strdisplaywidth(c, width)
    let byte += len(c)
  endfor
  " (Beyond the text: its end.)
  return max([0, len(a:line) - 1])
endfunction

function! s:warn(msg) abort
  echohl WarningMsg
  echomsg 'goda-term:' a:msg
  echohl None
endfunction
