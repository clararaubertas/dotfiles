#!/usr/bin/env zsh
echo
sleep 0.2
echo "\033[1msunrise," | lolcat
sleep 0.2
echo "\t parabellum\033[0m" | lolcat
sleep 0.2
echo
date +"  %A %b %d" | lolcat
echo
sleep 0.2
echo "  \t \033[1m$USER@$HOST" | lolcat
echo
curl -s 'v3.wttr.in/Chicago?u&format=%l:+%c%C+%t+%w+%m\n' | lolcat
read
