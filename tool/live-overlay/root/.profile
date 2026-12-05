# HellCake15 Live: start the console menu on the first root login.
if [ -n "${BASH_VERSION:-}" ] && [ -f /etc/bash.bashrc ]; then
    . /etc/bash.bashrc
fi
[ -f /etc/profile.d/hellcake15.sh ] && . /etc/profile.d/hellcake15.sh

if [ -t 0 ] && [ -z "${HELLCAKE15_STARTED:-}" ] && [ "$(id -u)" -eq 0 ]; then
    export HELLCAKE15_STARTED=1
    exec /usr/local/bin/hellcake15-menu
fi
