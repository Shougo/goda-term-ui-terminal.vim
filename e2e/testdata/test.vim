" The end-to-end scenario: the UI terminal in a real Vim or Neovim. Failures go
" to $GODA_TERM_RESULT; it says "ok" at the end.

set nocompatible
set encoding=utf-8
set nomore
syntax on
let s:errors = []
let s:result = $GODA_TERM_RESULT

execute 'set runtimepath^=' . fnameescape($GODA_VIM_DIR)
execute 'set runtimepath^=' . fnameescape($GODA_TERM_DIR)
execute 'set runtimepath^=' . fnameescape($GODA_TERM_UI_DIR)
let g:goda_term#binary = $GODA_TERM_BINARY
" goda-term sets it.
let $EDITOR = ''

function! s:check(name, got, want) abort
  if a:got !=# a:want
    call add(s:errors, printf('%s: got %s, want %s', a:name, string(a:got), string(a:want)))
  endif
endfunction

" Wait for {cond} (an expression) to be true, 5 seconds at most: the job
" writes when it gets to it.
function! s:wait(cond, bufnr = bufnr('%')) abort
  for _ in range(250)
    if eval(a:cond)
      return v:true
    endif
    if has('nvim') || getbufvar(a:bufnr, '&buftype') !=# 'terminal'
      sleep 20m
    else
      call term_wait(a:bufnr, 20)
    endif
  endfor
  let lines = getbufvar(a:bufnr, '&buftype') ==# 'terminal' ? s:lines('') : getbufline(a:bufnr, 1, '$')
  " (Is the job of the terminal running?)
  let job = has('nvim') ? getbufvar(a:bufnr, 'terminal_job_id', -1) : -1
  let status = job > 0 ? ' job ' . job . ' ' . string(jobwait([job], 0)) : ''
  call add(s:errors, 'timed out: ' . a:cond . ' ' . string(lines) . status)
  return v:false
endfunction

" The lines of the job: Vim shows them in the buffer in Terminal-Job mode
" only (its screen has them meanwhile).
function! s:lines(pattern) abort
  if has('nvim')
    let lines = getbufline(s:buf, 1, '$')
  else
    let lines = map(range(1, term_getsize(s:buf)[0]), {_, r -> term_getline(s:buf, r)})
  endif
  return filter(lines, {_, l -> l =~# a:pattern})
endfunction

" Vim: the buffer as the job's screen is.
function! s:refresh() abort
  if !has('nvim') && bufnr('%') == s:buf
    call feedkeys("\<C-\>\<C-n>i\<C-\>\<C-n>", 'xt')
  endif
endfunction

" The error messages since the last call.
function! s:errmsgs() abort
  let msgs = split(execute('messages'), "\n")
  let new = msgs[get(s:, 'nmsgs', 0) :]
  let s:nmsgs = len(msgs)
  return join(new, "\n")
endfunction

" What the job calls by OSC 51 with other arguments than those of the shim:
" no file is deleted, nothing goes to the terminal of Vim.
function! s:terminal_api() abort
  let file = tempname()
  call writefile(['x'], file)
  let script = tempname()
  call writefile(["\e]51;" . json_encode(['call', 'Tapi_goda_term_gui_image',
        \ #{id: 1, path: file, width: 1, height: 1}]) . "\x07shown"], script)
  call goda_term#ui#do_action('send', #{str: 'cat ' . script})
  call s:wait('!empty(s:lines(''^shown$''))')
  call s:check('file kept', filereadable(file), 1)
  call Tapi_goda_term_image(s:buf, "a=T,i=5;\e\\\e]0;title\x07")
  call s:check('APC refused', getbufvar(s:buf, 'goda_term_ui_terminal_image_ids', []), [])
endfunction

function! s:terminal() abort
  if has('win32')
    " The drive first: 'isfname' of Neovim has no ":" there (\f).
    let [command, prompt, extra] = [['cmd.exe'], '\a:\\[^>]*>', {}]
  else
    let [command, prompt, extra] = [['sh'], '% ', #{env: #{PS1: '% '}}]
  endif
  " The options of the UI, given to every start.
  let s:terminal = #{uiParams: #{terminal: #{
        \ command: command, promptPattern: prompt, extraTermOptions: extra,
        \ }}}
  call goda_term#start(extend(#{name: 'term', ui: 'terminal'}, s:terminal))
  let s:buf = bufnr('%')
  call s:check('filetype', &filetype, 'goda-term-terminal')
  call s:check('variables', [b:goda_term_name, t:goda_term_ui_terminal_last_name,
        \ t:goda_term_ui_last_bufnr], ['term', 'term', s:buf])
  call s:check('sessions', goda_term#sessions(), ['term'])
  " A terminal job of the headless Neovim of MS-Windows gets no output and
  " exits at once (issue #1): the e2e test attaches a UI there.
  if !(has('nvim') && has('win32') && empty(nvim_list_uis()))
    call s:wait('!empty(s:lines(' . string('^' . prompt) . '))')

    " The job runs in the shim (not on MS-Windows).
    call s:check('shim', getbufvar(s:buf, 'goda_term_ui_terminal_pid', 0) > 0,
          \ !has('win32'))
    if !has('nvim') && !has('win32')
      call s:terminal_api()
    endif
    call goda_term#ui#do_action('send', #{str: 'echo hello'})
    call s:wait('len(s:lines(''^hello$'')) == 1')

    " cd: the job is there.
    let dir = resolve(fnamemodify(tempname(), ':p')) . (has('win32') ? '' : "it's")
    call mkdir(dir, 'p')
    call goda_term#ui#do_action('cd', #{directory: dir})
    call s:check('last directory', t:goda_term_ui_last_directory, dir)
    if has('win32')
      call goda_term#ui#do_action('send', #{str: 'cd'})
      " cmd.exe shows backslashes: Neovim may give tempname() slashes.
      let shown = escape(tr(dir, '/', '\'), '\.~[]*')
      call s:wait('!empty(s:lines(' . string('^' . shown . '$') . '))')
    else
      " The shell compares: the directory printed may wrap in the terminal
      " (the temporary directory of macOS is long); the result is short.
      call goda_term#ui#do_action('send', #{str:
            \ 'echo "directory-$([ "$(pwd)" = ' . shellescape(dir)
            \ . ' ] && echo ok || echo ng)"'})
      call s:wait('!empty(s:lines(''^directory-\(ok\|ng\)$''))')
      call s:check('directory of the job', s:lines('^directory-\(ok\|ng\)$'),
            \ ['directory-ok'])
    endif

    " The prompts: before the cursor, and after it.
    if !has('win32')
      call s:refresh()
      call cursor(search('^hello$', 'w'), 1)
      call goda_term#ui#do_action('previousPrompt')
      call s:check('previousPrompt', [getline('.'), col('.')], ['% echo hello', 3])
      call goda_term#ui#do_action('nextPrompt')
      call s:check('nextPrompt', getline('.') =~# '^% cd ', v:true)
      call goda_term#ui#do_action('previousPrompt')
      call cursor(0, col('$') - 1)
      call s:check('get_input', goda_term#ui#get_input(), 'echo hello')
      call cursor(0, 6)
      call s:check('get_input in the line', goda_term#ui#get_input(), 'echo')
      call cursor(0, 1)
      call s:check('get_input in the prompt', goda_term#ui#get_input(), '')
      " executeLine: that of the cursor again.
      call goda_term#ui#do_action('executeLine')
      call s:wait('len(s:lines(''^hello$'')) >= 2')
      " The job has $EDITOR (for "git commit"): it is set before it starts.
      if !has('win32')
        call s:check('$EDITOR', $EDITOR !=# '', v:true)
        " The shell compares: $EDITOR printed may wrap in the terminal (a
        " long path of the server); the result is short.
        call goda_term#ui#do_action('send', #{str:
              \ 'echo "editor-$([ "$EDITOR" = ' . shellescape($EDITOR)
              \ . ' ] && echo ok || echo ng)"'})
        call s:wait('!empty(s:lines(''^editor-\(ok\|ng\)$''))')
        call s:check('$EDITOR of the job', s:lines('^editor-\(ok\|ng\)$'),
              \ ['editor-ok'])
      endif
      " The state the program says (OSC 7501): Vim gets it from the shim.
      if has('nvim') ? exists('##TermRequest') : !has('win32')
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]7501;state=working:app=t\\033\\\\'"})
        call s:wait('get(b:goda_term_program_status, "state", "") ==# "working"')
        call s:check('program status', [b:goda_term_program_status,
              \ b:goda_term_program_status_unseen],
              \ [#{state: 'working', app: 't'}, v:false])
        " Said in another tab page: unseen until it is entered.
        tabnew
        call goda_term#ui#terminal#_send(s:buf, getbufvar(s:buf, '&channel'),
              \ "printf '\\033]7501;state=done:app=t\\033\\\\'\r")
        call s:wait('get(getbufvar(' . s:buf . ', "goda_term_program_status"),'
              \ . ' "state", "") ==# "done"', s:buf)
        call s:check('program status unseen',
              \ getbufvar(s:buf, 'goda_term_program_status_unseen'), v:true)
        tabclose
        execute 'buffer' s:buf
        call s:check('program status seen', b:goda_term_program_status_unseen, v:false)
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]7501;state=clear\\033\\\\'"})
        call s:wait('empty(b:goda_term_program_status)')
        " The progress of ConEmu (OSC 9;4), until OSC 7501 or a prompt.
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]9;4;1;42\\007'"})
        call s:wait('get(b:goda_term_program_status, "progress", "") ==# "42"')
        call s:check('progress', b:goda_term_program_status,
              \ #{state: 'working', progress: '42'})
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]9;4;0\\007'"})
        call s:wait('empty(b:goda_term_program_status)')
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]9;4;2\\007'"})
        call s:wait('get(b:goda_term_program_status, "state", "") ==# "error"')
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]133;A\\007'"})
        call s:wait('empty(b:goda_term_program_status)')
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]7501;state=done\\033\\\\\\033]9;4;3\\007'; echo progressed"})
        call s:wait('!empty(s:lines(''^progressed$''))')
        call s:check('progress after OSC 7501', b:goda_term_program_status,
              \ #{state: 'done'})
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]7501;state=clear\\033\\\\\\033]133;A\\007'"})
        call s:wait('empty(b:goda_term_program_status)')
      endif
      " The prompts of OSC 133: nextPrompt and previousPrompt go to where
      " B is.  The lines longer than the screen (the command line too): Vim
      " 9.2.0336 and later has each in a line of the buffer, but in rows of
      " the screen.
      if has('nvim') ? exists('##TermRequest') : !has('win32')
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]133;A\\007p1> \\033]133;B\\007cmd1\\n"
              \ . repeat('x', 200) . "\\n"
              \ . "\\033]133;A\\007p2> \\033]133;B\\007cmd2\\n'"})
        call s:wait('!empty(s:lines(''^p2> cmd2$''))')
        call s:refresh()
        call cursor(search('^p2> cmd2$', 'w'), 1)
        call goda_term#ui#do_action('previousPrompt')
        call s:check('previousPrompt of OSC 133', [getline('.'), col('.')], ['p1> cmd1', 5])
        call goda_term#ui#do_action('nextPrompt')
        call s:check('nextPrompt of OSC 133', [getline('.'), col('.')], ['p2> cmd2', 5])
      endif
      " The notifications (OSC 9, 777): to the autocommand, or a message.
      if has('nvim') ? exists('##TermRequest') : !has('win32')
        let s:notifications = []
        augroup test-notification
          autocmd User GodaTermUiTerminalNotification
                \ call add(s:notifications, g:goda_term_ui_terminal_notification)
        augroup END
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]9;hi there\\007\\033]9;4;1;50\\007"
              \ . "\\033]777;notify;T;the body\\033\\\\'"})
        call s:wait('len(s:notifications) >= 2')
        call s:check('notifications', s:notifications, [
              \ #{bufnr: s:buf, title: '', body: 'hi there'},
              \ #{bufnr: s:buf, title: 'T', body: 'the body'}])
        augroup test-notification
          autocmd!
        augroup END
        call s:errmsgs()
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]9;said\\007'; echo notified"})
        call s:wait('!empty(s:lines(''^notified$''))')
        call s:check('notification message', s:errmsgs() =~# 'said', v:true)
      endif
      " A password the job reads (no echo): asked, and typed with a new line.
      if !has('win32')
        let s:asked = []
        call goda_term#ui#terminal#password#_set_input(
              \ {prompt -> add(s:asked, prompt)->len() ? 'secret' : ''})
        call goda_term#ui#do_action('send', #{str:
              \ 'stty -echo; printf "Pass: "; read -r pw; stty echo; echo; echo "got:$pw"'})
        call s:wait('!empty(s:lines(''^Pass: \=$''))')
        " (Vim: the timer of the prompt is not run by term_wait().)
        for _ in range(100)
          if !empty(s:asked)
            break
          endif
          sleep 20m
        endfor
        call s:wait('!empty(s:lines(''^got:secret$''))')
        call s:check('password asked', s:asked, ['Pass: '])
        " Not with the param passwordPrompt false.
        let b:goda_term_ui_terminal_password_prompt = v:false
        call goda_term#ui#do_action('send', #{str:
              \ 'stty -echo; printf "Pass: "; read -r pw; stty echo; echo; echo "got2:$pw"'})
        call s:wait('!empty(s:lines(''^Pass: $''))')
        sleep 300m
        call s:check('password not asked', s:asked, ['Pass: '])
        call goda_term#ui#terminal#_send(s:buf, getbufvar(s:buf, '&channel'), "typed\r")
        call s:wait('!empty(s:lines(''^got2:typed$''))')
        let b:goda_term_ui_terminal_password_prompt = v:true
      endif
      " The directory the shell says by OSC 7: the tab page goes there
      " (Vim: with 'autoshelldir').
      if has('nvim') ? exists('##TermRequest') : exists('+autoshelldir')
        if !has('nvim')
          set autoshelldir
        endif
        let osc = resolve(fnamemodify(tempname(), ':p')) . '/osc 7'
        call mkdir(osc, 'p')
        " Percent-encoded.
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]7;file://localhost%s\\033\\\\' "
              \ . shellescape(substitute(osc, ' ', '%20', 'g'))})
        call s:wait('getcwd() ==# ' . string(osc))
        call s:check('OSC 7', [getcwd(), getcwd(-1, 0),
              \ t:goda_term_ui_last_directory, b:goda_term_terminal_cwd],
              \ [osc, osc, osc, osc])
        " Another host's (ssh): not followed (Neovim: Vim does not see the
        " host).
        if has('nvim')
          call goda_term#ui#do_action('send', #{str:
                \ "printf '\\033]7;file://elsewhere.invalid%s\\033\\\\' "
                \ . shellescape(fnamemodify(osc, ':h')) . '; echo remote-said'})
          call s:wait('!empty(s:lines(''^remote-said$''))')
          call s:check('OSC 7 of another host', getcwd(), osc)
        else
          set noautoshelldir
        endif
      endif
    endif

  endif

  " Shown again from another window: the same buffer and job.
  wincmd n
  call goda_term#start(extend(#{name: 'term', ui: 'terminal'}, s:terminal))
  call s:check('again', bufnr('%'), s:buf)

  " An unknown action says so.
  call s:errmsgs()
  call goda_term#ui#do_action('unknown')
  call s:check('unknown action', s:errmsgs() =~# 'no such action', v:true)
  " Without a command.
  call goda_term#start(#{name: 'nocmd', ui: 'terminal', uiParams: #{terminal: #{command: []}}})
  call s:check('no command', s:errmsgs() =~# '"command"', v:true)
  call s:check('get_current', goda_term#get_current('term').ui, 'terminal')
endfunction

" The lines of the screen of the terminal {bufnr}.
function! s:screen(bufnr) abort
  if has('nvim')
    return getbufline(a:bufnr, 1, '$')
  endif
  return map(range(1, term_getsize(a:bufnr)[0]), {_, r -> term_getline(a:bufnr, r)})
endfunction

" The images (|goda-term-ui-terminal-images|): a job in the shim of the
" editor (the binary in its hidden mode), as the UI starts it when the
" editor shows images (a headless one does not).
function! s:images() abort
  call s:check('shim info', goda_term#ui#terminal#_shim_info(),
        \ #{editor: has('nvim') ? 'nvim' : 'vim'})
  if has('win32')
    return
  endif
  " An image of 1x1 pixel in 2x2 cells.
  let png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
  let script = printf("printf 'x\\n\\033_Ga=T,f=100,c=2,r=2;%s\\033\\\\\\nafter\\n'; sleep 30", png)
  let editors = has('nvim') ? ['nvim'] : ['vim']
  if has('image_popup') && exists('v:imagebackend')
    " (Its sequences go to the output of the test.)
    let &imageprotocol = &term .. ':kitty'
    call add(editors, 'gvim')
  endif
  for editor in editors
    new
    let params = #{command: [$GODA_TERM_BINARY, 'sh', '-c', script],
          \ extraTermOptions: #{env: #{GODA_TERM_IMAGE_SHIM: editor,
          \   GODA_TERM_IMAGE_CELL: '8x16'}},
          \ split: '', startInsert: v:false}
    let bufnr = goda_term#ui#terminal#_new(params, getcwd()).bufnr
    let ph = nr2char(0x10eeee)
    if !s:wait('getbufvar(' . bufnr . ', "goda_term_ui_terminal_pid", 0) > 0'
          \ . ' && index(s:screen(' . bufnr . '), "after") >= 0', bufnr)
      bwipeout!
      continue
    endif
    let lines = s:screen(bufnr)
    if editor ==# 'gvim'
      " The marker of the image 1, then spaces; its popup there.
      call s:check(editor . ' marker', lines[1 : 2],
            \ [ph . nr2char(0x300) . nr2char(0x300) . nr2char(0x301) . ' ', '  '])
      " (Timers: not run by term_wait().)
      for _ in range(100)
        if len(popup_list()) == 1
          break
        endif
        sleep 20m
      endfor
      call s:check(editor . ' popup', map(popup_list(),
            \ {_, p -> [popup_getpos(p).line, popup_getpos(p).col]}),
            \ [[win_screenpos(0)[0] + 1, win_screenpos(0)[1]]])
      bwipeout!
      call s:check(editor . ' popup closed', popup_list(), [])
      continue
    endif
    " The placeholders: their row, and the image id in their color.
    call s:check(editor . ' placeholders', map(lines[1 : 2],
          \ {_, l -> l->split('\zs')->filter({_, c -> c[: 3] ==# ph})->len()}), [2, 2])
    if editor ==# 'vim'
      call s:check(editor . ' image ids', len(b:goda_term_ui_terminal_image_ids), 1)
      let fg = term_scrape(bufnr, 2)[0].fg
      call s:check(editor . ' image color', printf('#%06x',
            \ b:goda_term_ui_terminal_image_ids[0] % 0x1000000), fg)
    endif
    bwipeout!
  endfor
endfunction

try
  call s:terminal()
  call s:images()
catch
  call add(s:errors, v:throwpoint . ': ' . v:exception)
endtry
" Nothing in the log either: an error in a notification is only there.
call s:check('log', goda#log(), [])
call writefile(s:errors + (empty(s:errors) ? ['ok'] : []) + goda#log(), s:result)
call goda#stop()
qall!
