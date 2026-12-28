# Added by Kiro CLI
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="${PATH:+$PATH:}$HOME/.local/bin" ;; esac
# Amazon Q post block. Keep at the bottom of this file.
[[ -f "${HOME}/Library/Application Support/amazon-q/shell/zprofile.post.zsh" ]] && builtin source "${HOME}/Library/Application Support/amazon-q/shell/zprofile.post.zsh"

export CLICOLOR=1
export LSCOLORS="GxFxCxDxBxegedabagaced"

### alias
alias ip='curl ifconfig.io'

if type trash > /dev/null 2>&1; then
   alias rm='trash -F'
fi

##### zsh-completions
#fpath=(path/to/zsh-completions/src $fpath)

##### pure
#autoload -U promptinit; promptinit
#prompt pure

##### anyenv
# eval "$(anyenv init -)"

##### go
# export GOPATH=$HOME
# export PATH=$PATH:$GOPATH/bin

##### peco
function peco-src () {
  local selected_dir=$(ghq list -p | peco --query "$LBUFFER")
  if [ -n "$selected_dir" ]; then
    BUFFER="cd ${selected_dir}"
    zle accept-line
  fi
  zle clear-screen
}
zle -N peco-src
bindkey '^G' peco-src

function peco-history-selection() {
    BUFFER=`history -n 1 | tail -r  | awk '!a[$0]++' | peco`
    CURSOR=$#BUFFER
    zle reset-prompt
}
zle -N peco-history-selection
bindkey '^R' peco-history-selection

##### direnv
#eval "$(direnv hook zsh)"

##### ebenv
# export PATH="$HOME/.rbenv/bin:$PATH"

##### starship
eval "$(starship init zsh)"

