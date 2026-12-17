" The passwords that the job of a terminal reads
" (|goda-term-ui-terminal-password|): the shim says when its pseudo
" terminal is in canonical mode with no echo (sudo, ssh, ...), and the
" password is asked with inputsecret(), in the window of the terminal, and
" typed in the job with a new line (not in a history).

" The shim says the job reads a password ({on}), or no more, in the terminal
" {bufnr}.
function! goda_term#ui#terminal#password#_said(bufnr, on) abort
  if !getbufvar(a:bufnr, 'goda_term_ui_terminal_password_prompt', v:false)
    return
  endif
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_password', a:on)
  if !a:on
    return
  endif
  " Asked when the terminal is the current buffer: now, or once it is
  " entered (a terminal in another tab page).
  execute printf('augroup goda-term-ui-terminal-password-%d', a:bufnr)
  autocmd!
  execute printf('autocmd BufEnter <buffer=%d> call s:ask_later(%d)',
        \ a:bufnr, a:bufnr)
  augroup END
  if bufnr('%') == a:bufnr
    call s:ask_later(a:bufnr)
  endif
endfunction

" Out of the callback of the job: inputsecret() waits for the keys.
function! s:ask_later(bufnr) abort
  call timer_start(0, {-> s:ask(a:bufnr)})
endfunction

" The function that asks the password, with its prompt: inputsecret() (the
" tests give theirs).
let s:input = function('inputsecret')

function! goda_term#ui#terminal#password#_set_input(input) abort
  let s:input = a:input
endfunction

function! s:ask(bufnr) abort
  if !getbufvar(a:bufnr, 'goda_term_ui_terminal_password', v:false)
        \ || bufnr('%') != a:bufnr
    return
  endif
  call setbufvar(a:bufnr, 'goda_term_ui_terminal_password', v:false)
  execute printf('autocmd! goda-term-ui-terminal-password-%d', a:bufnr)
  try
    let password = call(s:input, [s:prompt(a:bufnr)])
  catch /^Vim:Interrupt$/
    let password = ''
  endtry
  " (Nothing: the keys go on to the job, as without it.)
  if type(password) != v:t_string || password ==# ''
    return
  endif
  call goda_term#ui#terminal#_send(a:bufnr, getbufvar(a:bufnr, '&channel'),
        \ password . "\r")
  let password = ''
endfunction

" The prompt of the password: the last line of the terminal that is not
" blank ("[sudo] password for ...:").
function! s:prompt(bufnr) abort
  if has('nvim')
    let lines = getbufline(a:bufnr, 1, '$')
  else
    let lines = range(1, term_getcursor(a:bufnr)[0])
          \ ->map({_, r -> term_getline(a:bufnr, r)})
  endif
  let line = lines->filter({_, l -> l =~# '\S'})->get(-1, '')->trim()
  return (line ==# '' ? 'Password:' : line) . ' '
endfunction
