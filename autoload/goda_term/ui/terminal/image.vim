" The images of the kitty graphics protocol that the job of a terminal
" shows (|goda-term-ui-terminal-images|). The job runs in a shim (the
" binary in its hidden mode, internal/shim) that turns each image into
" text of the terminal and sends the image itself here:
"
" - Neovim, and Vim in a terminal: kitty's Unicode placeholders, that the
"   terminal of the editor draws as the image. The image comes as the APC
"   of a virtual placement (U=1), that goes on to that terminal: in Neovim
"   by TermRequest (goda_term#ui#terminal#_term_request()), in Vim by the
"   terminal API (Tapi_goda_term_image()).
" - GVim: a marker of the image in its first cell (the placeholder
"   character and three combining characters, its id in base 112), and
"   spaces. The image comes in a file (Tapi_goda_term_gui_image()), and is
"   a popup at its marker in each window of the buffer.

" How the editor shows the images: {editor: "nvim", "vim" or "gvim" (the
" shim's), cell: [width, height] in pixels}, or {} for not at all.
function! goda_term#ui#terminal#image#info() abort
  if has('nvim')
    return v:lua.require('goda_term.ui.terminal.image').info()
  endif
  if !has('image') || !exists('v:imagebackend')
    return {}
  endif
  let cell = exists('*getcellpixels') ? getcellpixels() : []
  if len(cell) != 2 || cell[0] <= 0 || cell[1] <= 0
    let cell = [10, 20]
  endif
  if has('gui_running')
    return has('image_popup') && v:imagebackend !=# 'none'
          \ ? #{editor: 'gvim', cell: cell} : {}
  endif
  " The terminal of Vim speaks the protocol ('imageprotocol'), and gets
  " the image id in the color of the placeholders.
  return v:imagebackend ==# 'kitty' && &termguicolors
        \ ? #{editor: 'vim', cell: cell} : {}
endfunction

" What the shim says (Tapi_goda_term_shim(), and the APC
" "goda-term-shim;kind=value" in Neovim): the process of the command
" ("pid"), that of the job being the shim's; whether the job reads a
" password ("password", "1" or "0").
function! goda_term#ui#terminal#image#shim(bufnr, kind, value) abort
  if a:kind ==# 'pid'
    call setbufvar(a:bufnr, 'goda_term_ui_terminal_pid', str2nr(a:value))
  elseif a:kind ==# 'password'
    call goda_term#ui#terminal#password#_said(a:bufnr, a:value ==# '1')
  endif
endfunction

function! Tapi_goda_term_shim(bufnr, arg) abort
  if type(a:arg) == v:t_list && len(a:arg) == 2
    call goda_term#ui#terminal#image#shim(a:bufnr, a:arg[0], a:arg[1])
  endif
endfunction

" Vim in a terminal: the APC of an image ({body} without "ESC _ G" and its
" end), sent to the terminal of Vim. The ids are kept, to delete the
" images when the buffer is wiped out (once: the frames of a video keep
" one).
function! Tapi_goda_term_image(bufnr, body) abort
  " Only what the shim says: the job can write the OSC 51 too (a file shown
  " by cat), and this goes to the terminal of Vim as it is.
  if type(a:body) != v:t_string || a:body !~# s:apc
    return
  endif
  let id = a:body->matchstr('^[^;]*\<i=\zs\d\+')
  if id !=# '' && a:body =~# '^[^;]*\<a=T'
    let ids = getbufvar(a:bufnr, 'goda_term_ui_terminal_image_ids', [])
    if empty(ids)
      call s:on_wipe(a:bufnr)
    endif
    if index(ids, id) < 0
      call setbufvar(a:bufnr, 'goda_term_ui_terminal_image_ids', add(ids, id))
    endif
  endif
  call s:echoraw("\e_G" . a:body . "\e\\")
endfunction

" The body of an APC of the shim (transmit() of internal/shim).
const s:apc = '^\%(a=T,f=100,t=d,U=1,i=\d\+,c=\d\+,r=\d\+,q=2,\)\='
      \ . 'm=[01]\%(;[A-Za-z0-9+/=]*\)\=$'

" {seq} to the terminal of Vim: in the passthrough of tmux in it.
function! s:echoraw(seq) abort
  if $TMUX !=# ''
    call echoraw("\ePtmux;" . substitute(a:seq, "\e", "\e\e", 'g') . "\e\\")
  else
    call echoraw(a:seq)
  endif
endfunction

function! s:on_wipe(bufnr) abort
  execute printf('augroup goda_term_ui_terminal_image_%d', a:bufnr)
  autocmd!
  execute printf('autocmd BufWipeout <buffer=%d> call s:wipe(%d)', a:bufnr, a:bufnr)
  augroup END
endfunction

function! s:wipe(bufnr) abort
  for id in getbufvar(a:bufnr, 'goda_term_ui_terminal_image_ids', [])
    call s:echoraw(printf("\e_Ga=d,d=I,i=%s,q=2\e\\", id))
  endfor
  for img in values(get(s:gui, a:bufnr, {}))
    for popup in values(img.popups)
      call popup_close(popup)
    endfor
    call image_discard(img.image)
  endfor
  silent! call remove(s:gui, a:bufnr)
  execute printf('autocmd! goda_term_ui_terminal_image_%d', a:bufnr)
endfunction

" GVim: the images of each buffer, {bufnr: {id: #{image: image id, popups:
" {window id: popup id}, seq: its order}}}. The oldest go past s:max_images
" in a buffer.
let s:gui = {}
let s:seq = 0
let s:max_images = 100
let s:timer = -1
" The placeholder character, before the id (composing characters: a
" pattern does not find them).
let s:placeholder = nr2char(0x10eeee)

" GVim: the image {arg} of the shim: #{id, path (RGBA, deleted here), width,
" height, cols, rows}.
function! Tapi_goda_term_gui_image(bufnr, arg) abort
  " Only a file of the shim: the job can write the OSC 51 too (a file shown
  " by cat), and the file is deleted.
  if type(a:arg) != v:t_dict || type(get(a:arg, 'path')) != v:t_string
        \ || a:arg.path !~# '[/\\]goda-term-image-\d\+\.rgba$'
        \ || a:arg.path =~# '^[/\\]\{2}'
    return
  endif
  try
    let data = readblob(a:arg.path)
  catch
    return
  finally
    call delete(a:arg.path)
  endtry
  try
    let image = image_add(#{data: data, width: a:arg.width, height: a:arg.height})
  catch /^Vim\%((\a\+)\)\=:E1585:/
    " No image backend.
    return
  endtry
  if !has_key(s:gui, a:bufnr)
    let s:gui[a:bufnr] = {}
    if empty(getbufvar(a:bufnr, 'goda_term_ui_terminal_image_ids', []))
      call s:on_wipe(a:bufnr)
    endif
  endif
  let images = s:gui[a:bufnr]
  if has_key(images, a:arg.id)
    call s:discard(images, a:arg.id)
  endif
  let s:seq += 1
  let images[a:arg.id] = #{image: image, popups: {}, seq: s:seq}
  if len(images) > s:max_images
    call s:discard(images, sort(items(images),
          \ {a, b -> a[1].seq - b[1].seq})[0][0])
  endif
  if s:timer < 0
    " The text of the terminal changes without an event of Vim.
    let s:timer = timer_start(100, {-> s:update_all()}, #{repeat: -1})
  endif
  " (The marker comes after the call.)
  call timer_start(20, {-> s:update(a:bufnr)})
endfunction

function! s:discard(images, id) abort
  for popup in values(a:images[a:id].popups)
    call popup_close(popup)
  endfor
  call image_discard(a:images[a:id].image)
  call remove(a:images, a:id)
endfunction

function! s:update_all() abort
  call filter(s:gui, {bufnr, images -> bufexists(str2nr(bufnr))})
  if empty(s:gui)
    call timer_stop(s:timer)
    let s:timer = -1
    return
  endif
  for bufnr in keys(s:gui)
    call s:update(str2nr(bufnr))
  endfor
endfunction

" The highlight of the background of the terminal {bufnr} in the window
" {winid}: 'wincolor', or "Terminal" when it has a background, or Normal.
function! s:highlight(bufnr, winid) abort
  let wincolor = getwinvar(a:winid, '&wincolor')
  if wincolor !=# ''
    return wincolor
  endif
  let id = hlID('Terminal')
  return id > 0 && synIDattr(synIDtrans(id), 'bg#') !=# '' ? 'Terminal' : 'Normal'
endfunction

" The popups of the images of {bufnr} at their markers in the windows of
" the current tab page: an image whose marker is above the top of a window
" is not shown there, one past its bottom or its right edge is cut.
function! s:update(bufnr) abort
  let images = get(s:gui, a:bufnr, {})
  if empty(images)
    return
  endif
  " {id: {window id: [line, col, maxheight, maxwidth]}}.
  let shown = {}
  for winid in win_findbuf(a:bufnr)
    let info = getwininfo(winid)[0]
    if info.tabnr != tabpagenr()
      continue
    endif
    if term_getstatus(a:bufnr) =~# 'normal' || !get(info, 'terminal', 0)
      " Terminal-Normal mode: the lines of the window.
      let lines = getbufline(a:bufnr, info.topline, info.topline + info.height - 1)
      let leftcol = info.leftcol
    else
      " Terminal-Job mode: the screen of the terminal (its lines in the
      " buffer follow it when it is redrawn).
      let lines = range(1, min([info.height, term_getsize(a:bufnr)[0]]))
            \ ->map({_, r -> term_getline(a:bufnr, r)})
      let leftcol = 0
    endif
    for i in range(len(lines))
      let s = -1
      while 1
        let s = stridx(lines[i], s:placeholder, s + 1)
        if s < 0
          break
        endif
        " (UTF-8: 4 bytes, then 2 of each digit.)
        let ds = str2list(strpart(lines[i], s, 10))[1 :]
              \ ->map({_, c -> c - 0x300})
        if len(ds) != 3 || !empty(filter(copy(ds), {_, d -> d < 0 || d >= 112}))
          continue
        endif
        let id = (ds[0] * 112 + ds[1]) * 112 + ds[2]
        let col = strdisplaywidth(strpart(lines[i], 0, s)) - leftcol
        if !has_key(images, id) || col < 0 || col >= info.width
          continue
        endif
        let shown[id] = extend(get(shown, id, {}), {winid: [info.winrow + i,
              \ info.wincol + info.textoff + col, info.height - i,
              \ info.width - info.textoff - col]})
      endwhile
    endfor
  endfor
  for [id, img] in items(images)
    let at = get(shown, id, {})
    for [winid, popup] in items(img.popups)
      if !has_key(at, winid) || empty(popup_getpos(popup))
        call popup_close(popup)
        call remove(img.popups, winid)
      endif
    endfor
    for [winid, pos] in items(at)
      let [line, col, maxheight, maxwidth] = pos
      let opts = #{line: line, col: col, maxheight: maxheight, maxwidth: maxwidth}
      if has_key(img.popups, winid)
        let old = popup_getoptions(img.popups[winid])
        if old.line != line || old.col != col || old.maxheight != maxheight
              \ || old.maxwidth != maxwidth
          call popup_setoptions(img.popups[winid], opts)
        endif
        continue
      endif
      " Under its transparent pixels the background of the terminal (not
      " that of popups, Pmenu).
      let img.popups[winid] = popup_create('', extend(opts, #{
            \ pos: 'topleft', fixed: v:true, wrap: v:false,
            \ posinvert: v:false, padding: [0, 0, 0, 0],
            \ border: [0, 0, 0, 0], image: #{id: img.image}, zindex: 1,
            \ highlight: s:highlight(a:bufnr, winid),
            \ }))
    endfor
  endfor
endfunction
