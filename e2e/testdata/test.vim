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

    call goda_term#ui#do_action('send', #{str: 'echo hello'})
    call s:wait('len(s:lines(''^hello$'')) == 1')

    " cd: the job is there.
    let dir = resolve(fnamemodify(tempname(), ':p'))
    call mkdir(dir, 'p')
    call goda_term#ui#do_action('cd', #{directory: dir})
    call s:check('last directory', t:goda_term_ui_last_directory, dir)
    call goda_term#ui#do_action('send', #{str: has('win32') ? 'cd' : 'pwd'})
    call s:wait('!empty(s:lines(''^' . escape(dir, '\.~[]*') . '$''))')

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
      " The state the program says (OSC 7501): Neovim.
      if has('nvim') && exists('##TermRequest')
        call goda_term#ui#do_action('send', #{str:
              \ "printf '\\033]7501;state=working:app=t\\033\\\\'"})
        call s:wait('get(b:goda_term_program_status, "state", "") ==# "working"')
        call s:check('program status', [b:goda_term_program_status,
              \ b:goda_term_program_status_unseen],
              \ [#{state: 'working', app: 't'}, v:false])
        " Said in another tab page: unseen until it is entered.
        tabnew
        call chansend(getbufvar(s:buf, '&channel'),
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

try
  call s:terminal()
catch
  call add(s:errors, v:throwpoint . ': ' . v:exception)
endtry
" Nothing in the log either: an error in a notification is only there.
call s:check('log', goda#log(), [])
call writefile(s:errors + (empty(s:errors) ? ['ok'] : []) + goda#log(), s:result)
call goda#stop()
qall!
