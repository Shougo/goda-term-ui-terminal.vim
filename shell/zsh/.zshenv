# The ZDOTDIR of zsh in a terminal of goda-term-ui-terminal.vim with the param
# shellIntegration: the user's ZDOTDIR again, so zsh reads the user's own
# .zprofile, .zshrc and .zlogin after this file, then the integration.
if [[ -n ${GODA_TERM_ZDOTDIR+set} ]]; then
  ZDOTDIR=$GODA_TERM_ZDOTDIR
else
  unset ZDOTDIR
fi
unset GODA_TERM_ZDOTDIR

[[ -r ${ZDOTDIR:-$HOME}/.zshenv ]] && source "${ZDOTDIR:-$HOME}/.zshenv"

if [[ -o interactive ]]; then
  source "${${(%):-%x}:A:h:h}/goda_term.zsh"
fi
