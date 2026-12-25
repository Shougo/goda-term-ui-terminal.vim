" The Vim script of the UI "terminal": a terminal job of Vim or Neovim.

" The directory of the plugin.
const s:root = expand('<sfile>:p:h:h:h:h')

" Start the job of {params} in a new buffer of the current window: {bufnr,
" jobid, pid}.  {shell}: the shell integration to load ("zsh"), or "".
function! goda_term#ui#terminal#_new(params, cwd, shell = '') abort
  call goda_term#ui#_split(a:params)
  let opts = extend(deepcopy(a:params.extraTermOptions), #{cwd: a:cwd})
  " The directory of the command line (|goda-term-ui-terminal-command-line|).
  let io = tempname()
  call mkdir(io, 'p', 0o700)
  let opts.env = extend(get(opts, 'env', {})->copy(), #{GODA_TERM_IO: io})
  if a:shell ==# 'zsh'
    " (An empty one is the home directory, as unset.)
    if $ZDOTDIR !=# ''
      let opts.env.GODA_TERM_ZDOTDIR = $ZDOTDIR
    endif
    let opts.env.ZDOTDIR = s:root .. '/shell/zsh'
  endif
  if has('nvim')
    " :terminal would replace the current buffer.
    enew
    let jobid = jobstart(a:params.command, extend(opts, #{term: v:true}))
    let pid = jobpid(jobid)
  else
    let buf = term_start(a:params.command, extend(opts, #{curwin: v:true, term_kill: 'kill'}))
    let jobid = -1
    let pid = buf > 0 ? job_info(term_getjob(buf)).process : -1
  endif
  let bufnr = bufnr('%')
  call goda_term#ui#terminal#command_line#_init(bufnr, io)
  if has('nvim')
    if a:params.startInsert
      startinsert
    else
      stopinsert
    endif
  else
    " Vim redraws a terminal in Terminal-Job mode.
    startinsert
  endif
  call s:init_options(bufnr)
  call setbufvar(bufnr, 'goda_term_ui_terminal_password_prompt',
        \ get(a:params, 'passwordPrompt', v:true) ? v:true : v:false)
  call s:watch_status(bufnr)
  if has('nvim') && exists('##TermRequest')
    " TermRequest: in Lua, the cursor of the request is in its data.
    call v:lua.require('goda_term.ui.terminal.request').watch(bufnr,
          \ 'goda-term-ui-terminal-status')
  elseif exists('+autoshelldir')
    call s:watch_dir()
  endif
  return #{bufnr: bufnr, jobid: jobid, pid: pid}
endfunction

" The state of the program in the terminal {bufnr}, as it says by OSC 7501
" ("ESC ] 7501 ; state=done:app=claude ST"): its pairs in
" b:goda_term_program_status ({}: none, or "state=clear"), and whether it
" was said while the buffer was not shown in the current tab page in
" b:goda_term_program_status_unseen (until it is entered). Vim gives no OSC
" of a terminal to Vim script: the shim does (Tapi_goda_term_osc()).
function! s:watch_status(bufnr) abort
  call setbufvar(a:bufnr, 'goda_term_program_status', {})
  call setbufvar(a:bufnr, 'goda_term_program_status_unseen', v:false)
  augroup goda-term-ui-terminal-status
    execute 'autocmd! * <buffer=' . a:bufnr . '>'
    execute 'autocmd BufEnter <buffer=' . a:bufnr . '>'
          \ 'call s:set_status(' . a:bufnr . ', getbufvar(' . a:bufnr
          \ . ', "goda_term_program_status"), v:false)'
  augroup END
endfunction

" A request {request} of the terminal {bufnr} (Neovim), the cursor of the
" terminal at {cursor}.
function! goda_term#ui#terminal#_term_request(bufnr, request, cursor) abort
  call s:term_request(a:bufnr, a:request, a:cursor)
endfunction

" Set the state, and tell goda-term.vim when it changed (its source term_tab
" shows it).
function! s:set_status(bufnr, status, unseen) abort
  let old = getbufvar(a:bufnr, 'goda_term_program_status', {})
  let changed = type(old) != v:t_dict || old != a:status
        \ || getbufvar(a:bufnr, 'goda_term_program_status_unseen', v:false) != a:unseen
  call setbufvar(a:bufnr, 'goda_term_program_status', a:status)
  call setbufvar(a:bufnr, 'goda_term_program_status_unseen', a:unseen)
  if changed
    try
      call goda_term#fi#_status_changed()
    catch /^Vim\%((\a\+)\)\=:E117:/
      " (goda-term.vim older than it.)
    endtry
  endif
endfunction

" The answer to "ESC ] 7501 ; ? ST": what is understood.
const s:status_reply = "\e]7501;?:states=idle,working,done,blocked,error"
      \ . ":kinds=permission,question,auth\e\\"

function! s:term_request(bufnr, request, cursor) abort
  " An APC of the shim (|goda-term-ui-terminal-images|).
  if a:request =~# '^\%(\e_\)\=G'
    call v:lua.require('goda_term.ui.terminal.image').send(a:bufnr,
          \ a:request->substitute('^\e_', '', ''))
    return
  endif
  let shim = a:request->matchlist('^\%(\e_\)\=goda-term-shim;\(\w\+\)=\(.*\)')
  if !empty(shim)
    call goda_term#ui#terminal#image#shim(a:bufnr, shim[1], shim[2])
    return
  endif
  " The marks of the prompt (OSC 133).
  let mark = a:request->matchstr('^\%(\e]\)\=133;\zs\a')
  if mark !=# ''
    call s:prompt_mark(a:bufnr, mark, a:cursor)
  endif
  " The shell integration (|goda-term-ui-terminal-command-line|).
  let body = a:request->matchstr(
        \ '^\%(\e]\)\=\%(1337;\)\=\zs\%(133;\a\|goda-term-\a\+\)$')
  if body !=# ''
    " (Neovim: the row of the buffer, the cell from 0.)
    call goda_term#ui#terminal#command_line#_said(a:bufnr, body,
          \ empty(a:cursor) ? [] : [a:cursor[0], a:cursor[1]])
    return
  endif
  " The progress of ConEmu (OSC 9;4): the state of the program.
  let m = a:request->matchlist('^\%(\e]\)\=9;4\%(;\(\d*\)\%(;\(\d*\)\)\=\)\=;\=$')
  if !empty(m)
    call s:progress(a:bufnr, str2nr(m[1]), m[2])
    return
  endif
  " A notification (|goda-term-ui-terminal-notifications|): OSC 9 (but the
  " commands of ConEmu, "9;4;..."), OSC 777.
  let m = a:request->matchlist('^\%(\e]\)\=9;\(\_.*\)')
  if !empty(m) && m[1] !~# '^\d\+\%(;\|$\)'
    call s:notify(a:bufnr, '', m[1])
    return
  endif
  let m = a:request->matchlist('^\%(\e]\)\=777;notify;\([^;]*\);\(\_.*\)')
  if !empty(m)
    call s:notify(a:bufnr, m[1], m[2])
    return
  endif
  " (With "ESC ]" or without.)
  let url = a:request->matchstr('^\%(\e]\)\=7;\zsfile://.*')
  if url !=# ''
    call s:shell_dir(a:bufnr, url)
    return
  endif
  let body = a:request->matchstr('^\%(\e]\)\=7501;\zs.*')
  if body ==# ''
    return
  elseif body ==# '?'
    call chansend(getbufvar(a:bufnr, '&channel'), s:status_reply)
    return
  endif
  " "key=value:key=value".
  let status = {}
  for pair in body->split(':')
    let i = stridx(pair, '=')
    if i > 0
      let status[pair[: i - 1]] = pair[i + 1 :]
    endif
  endfor
  if get(status, 'state', '') ==# 'clear'
    let status = {}
  endif
  " Said by OSC 7501: OSC 9;4 is not looked at until "clear" or the next
  " prompt.
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_status_said', !empty(status))
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_progress', v:false)
  " (A Boolean as said in the doc: "&&" gives a Number.)
  call s:set_status(a:bufnr, status,
        \ !empty(status) && bufwinid(a:bufnr) < 0 ? v:true : v:false)
endfunction

" The progress of ConEmu ("ESC ] 9 ; 4 ; {state} ; {progress} ST") in the
" terminal {bufnr}, as the state of the program (b:goda_term_program_status):
" 1 working with its {progress} (a percentage), 2 error, 3 working, 4
" (paused) blocked, 0 (removed) none.  Not while the program says its state
" by OSC 7501.
function! s:progress(bufnr, state, progress) abort
  if getbufvar(a:bufnr, 'goda_term_ui_terminal_status_said', v:false)
    return
  endif
  let progress = a:progress ==# '' ? {}
        \ : #{progress: string(min([max([str2nr(a:progress), 0]), 100]))}
  if a:state == 1
    let status = extend(#{state: 'working'}, progress ?? #{progress: '0'})
  elseif a:state == 2
    let status = extend(#{state: 'error'}, progress)
  elseif a:state == 3
    let status = #{state: 'working'}
  elseif a:state == 4
    let status = extend(#{state: 'blocked'}, progress)
  elseif getbufvar(a:bufnr, 'goda_term_ui_terminal_progress', v:false)
    let status = {}
  else
    return
  endif
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_progress', !empty(status))
  call s:set_status(a:bufnr, status,
        \ !empty(status) && bufwinid(a:bufnr) < 0 ? v:true : v:false)
endfunction

" The mark {mark} of the prompt (OSC 133) in the terminal {bufnr}, the
" cursor of the terminal at {cursor} ([row of the buffer, cell from 0]): "A"
" its start, "B" that of the command line.
function! s:prompt_mark(bufnr, mark, cursor) abort
  if (a:mark ==# 'A' || a:mark ==# 'B') && len(a:cursor) >= 2 && a:cursor[0] >= 1
    call s:add_prompt(a:bufnr, a:mark, a:cursor[0], a:cursor[1])
  endif
  if a:mark !=# 'A'
    return
  endif
  " A new program: OSC 9;4 again, and the state of its progress is gone.
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_status_said', v:false)
  if getbufvar(a:bufnr, 'goda_term_ui_terminal_progress', v:false)
    call setbufvar(a:bufnr, 'goda_term_ui_terminal_progress', v:false)
    call s:set_status(a:bufnr, {}, v:false)
  endif
endfunction

" The prompts of each terminal, by OSC 133 (|goda-term-ui-terminal-prompts|):
" where its command line starts (B), or the prompt (A) when the shell does
" not say it.  Neovim: extmarks, that follow the lines (the scrollback cut),
" and b:goda_term_ui_terminal_prompt_cells, the cells of their columns (by
" their ids).  Vim: b:goda_term_ui_terminal_prompts, #{lnum, cell, text:
" the prompt before the cell}, the text to see whether the line is still
" there (or where it went, s:prompts()).  b:goda_term_ui_terminal_prompt_open:
" the last is an A, that the next B moves.
if has('nvim')
  let s:prompt_ns = nvim_create_namespace('goda_term.ui.terminal.prompt')
endif

function! s:add_prompt(bufnr, mark, lnum, cell) abort
  let open = getbufvar(a:bufnr, 'goda_term_ui_terminal_prompt_open', v:false)
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_prompt_open', a:mark ==# 'A')
  if has('nvim')
    let cells = getbufvar(a:bufnr, 'goda_term_ui_terminal_prompt_cells', {})
    let opts = #{right_gravity: v:false}
    if a:mark ==# 'B' && open
      let opts.id = get(getbufvar(a:bufnr, 'goda_term_ui_terminal_prompt_last', {}), 'id', 0)
      if opts.id == 0
        call remove(opts, 'id')
      endif
    endif
    try
      let id = nvim_buf_set_extmark(a:bufnr, s:prompt_ns, a:lnum - 1, 0, opts)
    catch
      " (Not a line of the buffer.)
      return
    endtry
    let cells[id] = a:cell
    call setbufvar(a:bufnr, 'goda_term_ui_terminal_prompt_cells', cells)
    call setbufvar(a:bufnr, 'goda_term_ui_terminal_prompt_last', #{id: id})
    return
  endif
  let prompts = getbufvar(a:bufnr, 'goda_term_ui_terminal_prompts', [])
  " (The mark is said at the cursor.)
  let line = term_getline(a:bufnr, '.')
  let prompt = #{lnum: a:lnum, cell: a:cell, text: s:cells(line, a:cell)}
  if a:mark ==# 'B' && open && !empty(prompts)
    let prompts[-1] = prompt
  else
    call add(prompts, prompt)
  endif
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_prompts', prompts)
endfunction

" The characters of {line} in its first {cells} cells.
function! s:cells(line, cells) abort
  let text = ''
  for c in split(a:line, '\zs')
    if strdisplaywidth(text . c) > a:cells
      break
    endif
    let text .= c
  endfor
  return text
endfunction

" The prompts of the terminal {bufnr} still there: [[lnum, cell]...], in
" the order of the lines.
function! s:prompts(bufnr) abort
  if has('nvim')
    let cells = getbufvar(a:bufnr, 'goda_term_ui_terminal_prompt_cells', {})
    return nvim_buf_get_extmarks(a:bufnr, s:prompt_ns, 0, -1, {})
          \ ->map({_, m -> [m[1] + 1, get(cells, m[0], 0)]})
  endif
  " Vim gives the lines scrolled out of the screen (term_getscrolled()) once
  " it has read the output it got (in Terminal-Normal mode, once it leaves
  " it), and s:wrapped_rows() may take a full row for a wrapped one: the
  " line of a prompt may be later than it was said, by a screen at most. It
  " is the first line of its text from there, after the prompt before it.
  let last = getbufinfo(a:bufnr)[0].linecount
  let height = term_getsize(a:bufnr)[0]
  let prompts = []
  let prev = 0
  for p in getbufvar(a:bufnr, 'goda_term_ui_terminal_prompts', [])
    let lnum = max([p.lnum, prev + 1])
    " (The lines of the buffer lose the spaces at their end.)
    let text = substitute(p.text, '\s\+$', '', '')
    if text !=# '' && lnum <= last
      let lnum = range(lnum, min([last, lnum + height]))
            \ ->filter({_, l -> stridx(getbufline(a:bufnr, l)[0], text) == 0})
            \ ->get(0, 0)
    endif
    if lnum < 1 || lnum > last
      " Not there: the scrollback was cut ('termwinscroll').
      continue
    endif
    let p.lnum = lnum
    let prev = lnum
    call add(prompts, p)
  endfor
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_prompts', prompts)
  return prompts->copy()->map({_, p -> [p.lnum, p.cell]})
endfunction

" The cursor to the next prompt (the previous one: {flags} has "b") of the
" current buffer: those said by OSC 133, or else those of {pattern} (a Vim
" regexp; "": none).
function! goda_term#ui#terminal#_search_prompt(pattern, flags) abort
  let prompts = s:prompts(bufnr('%'))
  if empty(prompts)
    if a:pattern !=# ''
      call goda_term#ui#_search_prompt(a:pattern, a:flags)
    endif
    return
  endif
  let lnum = line('.')
  let found = a:flags =~# 'b'
        \ ? prompts->copy()->filter({_, p -> p[0] < lnum})->get(-1, [])
        \ : prompts->copy()->filter({_, p -> p[0] > lnum})->get(0, [])
  if empty(found)
    return
  endif
  call cursor(found[0], 1)
  " (The cell: past the end of the line, its end.)
  execute 'normal!' (found[1] + 1) . '|'
endfunction

" The notification {title} and {body} of the job of the terminal {bufnr}:
" to the autocommand User GodaTermUiTerminalNotification, with
" g:goda_term_ui_terminal_notification; without one, a message.
function! s:notify(bufnr, title, body) abort
  if a:title ==# '' && a:body ==# ''
    return
  endif
  let g:goda_term_ui_terminal_notification =
        \ #{bufnr: a:bufnr, title: a:title, body: a:body}
  if exists('#User#GodaTermUiTerminalNotification')
    doautocmd <nomodeline> User GodaTermUiTerminalNotification
    return
  endif
  let msg = strtrans((a:title !=# '' ? a:title . ': ' : '') . a:body)
  if has('nvim')
    call luaeval('vim.notify(_A, vim.log.levels.INFO, {title = "goda-term"})', msg)
  else
    echomsg msg
  endif
endfunction

" The directory of the shell in the terminal {bufnr}, as it says by OSC 7
" ("ESC ] 7 ; file://HOST/DIR ST"), in b:goda_term_terminal_cwd: the tab
" pages of the session go there (:tcd), and their
" t:goda_term_ui_last_directory.  Neovim: Vim does it with 'autoshelldir'
" (s:watch_dir()).
function! s:shell_dir(bufnr, url) abort
  let m = a:url->matchlist('^file://\([^/]*\)\(/.*\)')
  if empty(m)
    return
  endif
  let [host, path] = m[1 : 2]
  " Not another host's (ssh).
  if host !=# '' && host !=? 'localhost'
        \ && host->tolower()->split('\.')[0] !=# hostname()->tolower()->split('\.')[0]
    return
  endif
  " Percent-decoded: the bytes of UTF-8.
  let dir = path->substitute('%\(\x\x\)',
        \ '\=eval(''"\x'' .. submatch(1) .. ''"'')', 'g')
  if has('win32') && dir =~# '^/\a:'
    " "/C:/Users".
    let dir = dir[1 :]
  endif
  if !isdirectory(dir)
    return
  endif
  call setbufvar(a:bufnr, 'goda_term_terminal_cwd', dir)
  for tabnr in range(1, tabpagenr('$'))
    if gettabvar(tabnr, 'goda_term_ui_last_bufnr', -1) == a:bufnr
      call s:tcd(tabnr, dir)
    endif
  endfor
endfunction

" :tcd {dir} in the tab page {tabnr}, and its t:goda_term_ui_last_directory.
function! s:tcd(tabnr, dir) abort
  call settabvar(a:tabnr, 'goda_term_ui_last_directory', a:dir)
  if !haslocaldir(-1, a:tabnr) || getcwd(-1, a:tabnr) !=# a:dir
    call win_execute(win_getid(tabpagewinnr(a:tabnr), a:tabnr),
          \ 'tcd ' . fnameescape(a:dir))
  endif
endfunction

" Vim: an OSC of the job {body} (without "ESC ]" and its end), that the
" shim gives by OSC 51 (|goda-term-ui-terminal-shim|), as Vim gives no OSC of
" a terminal to Vim script.
function! Tapi_goda_term_osc(bufnr, body) abort
  if type(a:body) != v:t_string
    return
  endif
  call s:term_request(a:bufnr, "\e]" . a:body, s:vim_cursor(a:bufnr))
endfunction

" Vim: the cursor of the terminal {bufnr}: the line of the buffer (the lines
" scrolled out of the screen, then the row of the screen), the cell from 0.
function! s:vim_cursor(bufnr) abort
  let [row, col] = term_getcursor(a:bufnr)[: 1]
  return [term_getscrolled(a:bufnr) + row - s:wrapped_rows(a:bufnr, row), col - 1]
endfunction

" Vim 9.2.0336 and later (reflow): the rows of the screen of the terminal
" {bufnr} up to {row} that go on the line before them, wrapped: the buffer
" has a line wrapped as one line.  Vim does not tell it: a row goes on when
" the row before it is full (its last cell written; term_scrape() gives a
" wide character in one entry); the first row, when the last line scrolled
" out fills its rows.
function! s:wrapped_rows(bufnr, row) abort
  if !has('patch-9.2.0336')
    return 0
  endif
  let cols = term_getsize(a:bufnr)[1]
  let wrapped = 0
  let scrolled = term_getscrolled(a:bufnr)
  if scrolled >= 1
    let width = getbufline(a:bufnr, scrolled)->get(0, '')->strdisplaywidth()
    let wrapped += width > 0 && width % cols == 0
  endif
  for r in range(1, a:row - 1)
    let wrapped += term_scrape(a:bufnr, r)->get(-1, {})
          \ ->get('chars', '') !=# ''
  endfor
  return wrapped
endfunction

" Vim: what the shell integration says by OSC 51 (|terminal-api|): Vim gives
" no other OSC to Vim script.
function! Tapi_goda_term_shell(bufnr, body) abort
  if type(a:body) != v:t_string
    return
  endif
  if a:body =~# '^133;\a'
    call s:prompt_mark(a:bufnr, a:body[4], s:vim_cursor(a:bufnr))
  endif
  call goda_term#ui#terminal#command_line#_said(a:bufnr, a:body,
        \ s:vim_cursor(a:bufnr))
endfunction

" Vim: 'autoshelldir' changes the directory of the current window (:lcd) as
" the shell says by OSC 7; in a terminal of goda-term, that of its tab page
" instead.
function! s:watch_dir() abort
  augroup goda-term-ui-terminal-dir
    autocmd!
    autocmd DirChanged window call s:dir_changed()
  augroup END
endfunction

function! s:dir_changed() abort
  if &buftype !=# 'terminal' || &filetype !=# 'goda-term-terminal'
        \ || get(t:, 'goda_term_ui_last_bufnr', -1) != bufnr('%')
    return
  endif
  let dir = getcwd()
  call setbufvar('%', 'goda_term_terminal_cwd', dir)
  let t:goda_term_ui_last_directory = dir
  " (It removes the directory of the window: 'autoshelldir' sets it again
  " when the shell says the same directory, without DirChanged.)
  execute 'tcd' fnameescape(dir)
endfunction

" The editor of the shim of the job (|goda-term-ui-terminal-shim|): {editor:
" "nvim", "vim" or "gvim", cell: [width, height] in pixels when it shows
" the images (goda_term#ui#terminal#image#info())}.
function! goda_term#ui#terminal#_shim_info() abort
  let info = goda_term#ui#terminal#image#info()
  return empty(info) ? #{editor: has('nvim') ? 'nvim' : 'vim'} : info
endfunction

" Show the buffer {bufnr} of the session again.
function! goda_term#ui#terminal#_switch(params, bufnr) abort
  call goda_term#ui#_split(a:params)
  execute 'buffer' a:bufnr
endfunction

function! s:init_options(bufnr) abort
  let winid = get(win_findbuf(a:bufnr), 0, -1)
  for [name, value] in items(#{list: 0, foldenable: 0, number: 0,
        \ relativenumber: 0, spell: 0, wrap: 0, colorcolumn: '',
        \ foldcolumn: 0, signcolumn: 'no'})
    call setwinvar(winid, '&' . name, value)
  endfor
  if exists('+statuscolumn')
    call setwinvar(winid, '&statuscolumn', '')
  endif
  if exists('+smoothscroll')
    " Neovim freezes in a terminal with 'smoothscroll'.
    call setwinvar(winid, '&smoothscroll', 0)
  endif
  call setbufvar(a:bufnr, '&bufhidden', 'hide')
  call setbufvar(a:bufnr, '&swapfile', 0)
  " Twice: after the ftplugin of Vim too.
  call setbufvar(a:bufnr, '&filetype', 'goda-term-terminal')
  call setbufvar(a:bufnr, '&filetype', 'goda-term-terminal')
endfunction

" The current directory of the job {pid} of the buffer {bufnr}: that the
" shell said by OSC 7 (Neovim), or that of the process, or that of the
" command line. {pid} is that of the command when it runs in the shim of the
" images (b:goda_term_ui_terminal_pid).
function! goda_term#ui#terminal#_get_cwd(pid, cmdline, bufnr = -1) abort
  let said = has('nvim') ? getbufvar(a:bufnr, 'goda_term_terminal_cwd', '') : ''
  if said !=# ''
    return said
  endif
  let pid = getbufvar(a:bufnr, 'goda_term_ui_terminal_pid', a:pid)
  let cwd = printf('/proc/%d/cwd', pid)
  if isdirectory(cwd)
    return resolve(cwd)
  elseif executable('lsof')
    " (A line for each field: "n" and the path.)
    return matchstr(system('lsof -a -d cwd -Fn -p ' . pid), '\nn\zs[^\n]*')
  endif
  let dir = matchstr(a:cmdline, '\W\%(cd\s\+\)\?\zs\%(\S\|\\\s\)\+$')
  " (Not expand() of the text of the terminal: it runs what is in
  " backquotes.)
  return dir =~# '^\~\%([/\\]\|$\)' ? expand('~') . dir[1 :] : dir
endfunction

" The command line: line {lnum} without the prompt.
function! goda_term#ui#terminal#_command_line(pattern, lnum = '.') abort
  return substitute(getline(a:lnum), a:pattern, '', '')
endfunction

" What is typed before the cursor in the command line; in Normal mode with
" the character under it.
function! goda_term#ui#terminal#_input(pattern) abort
  if !has('nvim') && mode() ==# 't'
    " The buffer of Vim does not follow the job in Terminal-Job mode.
    let line = term_getline('', '.')
    let before = s:cells(line, term_getcursor('')[1] - 1)
  else
    let line = getline('.')
    let before = strpart(line, 0, col('.') - 1)
    if mode() ==# 'n'
      let before .= matchstr(line, '.', len(before))
    endif
  endif
  let prompt = len(line) - len(substitute(line, a:pattern, '', ''))
  return strpart(before, prompt)
endfunction

" Send {keys} to the job.
function! goda_term#ui#terminal#_send(bufnr, jobid, keys) abort
  if has('nvim')
    call chansend(a:jobid, a:keys)
  else
    call term_sendkeys(a:bufnr, a:keys)
    redraw
  endif
endfunction

" Redraw the terminal: Vim does it in Terminal-Job mode, a moment later
" (many redraws in a row are one).
let s:timers = {}
function! goda_term#ui#terminal#_redraw(bufnr) abort
  if has('nvim')
    redraw
    return
  endif
  if has_key(s:timers, a:bufnr)
    call timer_stop(s:timers[a:bufnr])
  endif
  let s:timers[a:bufnr] = timer_start(75, {-> s:redraw(a:bufnr)})
endfunction

function! s:redraw(bufnr) abort
  silent! unlet s:timers[a:bufnr]
  let ids = win_findbuf(a:bufnr)
  if empty(ids) || mode() !=# 'n'
    return
  endif
  let winid = win_getid()
  call win_gotoid(ids[0])
  redraw
  silent! normal! A
  sleep 50m
  call feedkeys("\<C-\>\<C-n>", 'n')
  call win_gotoid(winid)
endfunction
