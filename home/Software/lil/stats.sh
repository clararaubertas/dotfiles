#!/bin/bash
fastfetch --kitty '/home/clara/.icons/somatic/Son of Somatic Win/Icons/Scaley Blue Drive.ico'
kitty @ launch --keep-focus --type=tab --cwd="$HOME/claude" zsh -ic "claude; exec zsh"
exec "$SHELL"
