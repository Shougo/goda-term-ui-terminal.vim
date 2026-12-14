# The shell integration of zsh for goda-term-ui-terminal.vim
# (|goda-term-ui-terminal-command-line|).  Its terminal gives the directory
# $GODA_TERM_IO; then this
#   - marks the prompt with OSC 133 (A: the prompt starts, B: the command line
#     starts, C: the command starts), so the editor knows where the command
#     line is and whether zsh waits for it,
#   - says the directory with OSC 7,
#   - lets the editor read the command line (the key CSI 23;6~, Ctrl+Shift+F11:
#     $GODA_TERM_IO/line is the cursor, then the command line) and replace it
#     (CSI 24;6~, Ctrl+Shift+F12: $GODA_TERM_IO/apply is the cursor, the flags
#     "r" (replace) and "x" (execute), then the command line).
# The cursor counts characters ($CURSOR).  zsh says "goda-term-line" and
# "goda-term-applied" when it did; in a terminal of Vim by OSC 51 (its
# terminal API), as Vim gives no other OSC to Vim script.
#
# Sourced by the param shellIntegration, or in .zshrc:
#   [[ -n $GODA_TERM_IO ]] && source /path/to/goda-term-ui-terminal.vim/shell/goda_term.zsh

[[ -n $GODA_TERM_IO && -o interactive ]] || return 0
(( ${+functions[__goda_term_say]} )) && return 0

zmodload zsh/zle zsh/parameter
autoload -Uz add-zsh-hook add-zle-hook-widget

# Say {body} to the editor: an OSC.
__goda_term_say() {
  if [[ -z $NVIM && -n $VIM_TERMINAL ]]; then
    print -n "\e]51;[\"call\",\"Tapi_goda_term_shell\",\"$1\"]\a"
  else
    print -n "\e]${1/#goda-term-/1337;goda-term-}\a"
  fi
}

# REPLY: {path} percent-encoded, byte by byte (in the C locale $s[i] is a
# byte).
__goda_term_urlencode() {
  emulate -L zsh
  local LC_ALL=C s=$1 c
  local -i i
  REPLY=
  for (( i = 1; i <= $#s; i++ )); do
    c=$s[i]
    if [[ $c == [A-Za-z0-9/._~-] ]]; then
      REPLY+=$c
    else
      printf -v c '%%%02X' "'$c"
      REPLY+=$c
    fi
  done
}

__goda_term_precmd() {
  __goda_term_say '133;A'
  __goda_term_urlencode $PWD
  print -n "\e]7;file://${HOST}${REPLY}\a"
}

__goda_term_preexec() {
  __goda_term_say '133;C'
}

__goda_term_line_init() {
  __goda_term_say '133;B'
}

__goda_term_query() {
  print -rn -- "$CURSOR"$'\n'"$BUFFER" >| "$GODA_TERM_IO/line" || return
  __goda_term_say 'goda-term-line'
}

__goda_term_apply() {
  local file=$GODA_TERM_IO/apply request
  [[ -r $file ]] || return
  # (A dot: the newlines at the end are kept.)
  request=$(command cat -- "$file"; print -n .) || return
  command rm -f -- "$file"
  request=${request%.}
  local cursor=${request%%$'\n'*}
  request=${request#*$'\n'}
  local flags=${request%%$'\n'*}
  request=${request#*$'\n'}
  [[ $flags == *r* ]] && BUFFER=$request
  (( cursor < 0 || cursor > $#BUFFER )) && cursor=$#BUFFER
  CURSOR=$cursor
  __goda_term_say 'goda-term-applied'
  [[ $flags == *x* ]] && zle accept-line
}

# At the first prompt: after the user's .zshrc (its keymaps).
__goda_term_init() {
  add-zsh-hook -d precmd __goda_term_init
  zle -N __goda_term_query
  zle -N __goda_term_apply
  local keymap
  for keymap in emacs viins vicmd; do
    bindkey -M $keymap '\e[23;6~' __goda_term_query
    bindkey -M $keymap '\e[24;6~' __goda_term_apply
  done
  add-zle-hook-widget line-init __goda_term_line_init
  add-zsh-hook preexec __goda_term_preexec
  add-zsh-hook precmd __goda_term_precmd
  __goda_term_say 'goda-term-ready'
  __goda_term_precmd
}
add-zsh-hook precmd __goda_term_init
