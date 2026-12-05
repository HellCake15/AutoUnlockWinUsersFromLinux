# HellCake15 Live console environment.
[ -n "${PS1:-}" ] || return 0

export PS1='\[\e[1;36m\]HellCake15\[\e[0m\]@\[\e[1;32m\]\h\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]# '
export EDITOR=nano
export PAGER=less

alias ll='ls -lah --color=auto'
alias la='ls -A --color=auto'
alias winpass='hellcake15-menu'
alias reset-win='hellcake15-winunlock'
