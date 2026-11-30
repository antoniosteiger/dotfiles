#!/bin/sh
# This wrapper script is invoked by xdg-desktop-portal-termfilechooser.
#
# For more information about input/output arguments read
# `xdg-desktop-portal-termfilechooser(5)`

set -e

if [ "$6" -ge 4 ]; then
    set -x
fi

multiple="$1"
directory="$2"
save="$3"
path="$4"
out="$5"

cmd="yazi"
termcmd="${TERMCMD:-kitty --title 'termfilechooser'}"

if [ "$save" = "1" ]; then
    # save a file: open yazi in the target folder. `q` saves the suggested
    # name into the folder you ended up in; Enter on an existing file picks
    # that file instead (overwrite); `Q` cancels (yazi writes no cwd-file).
    save_dir=$(dirname "$path")
    [ -d "$save_dir" ] || save_dir="$HOME"
    set -- --chooser-file="$out" --cwd-file="$out"".1" "$save_dir"
elif [ "$directory" = "1" ]; then
    # upload files from a directory
    set -- --chooser-file="$out" --cwd-file="$out"".1" "$path"
elif [ "$multiple" = "1" ]; then
    # upload multiple files
    set -- --chooser-file="$out" "$path"
else
    # upload only 1 file
    set -- --chooser-file="$out" "$path"
fi

command="$termcmd $cmd"
for arg in "$@"; do
    # escape double quotes
    escaped=$(printf "%s" "$arg" | sed 's/"/\\"/g')
    # escape special
    command="$command \"$escaped\""
done

sh -c "$command"

if [ "$save" = "1" ]; then
    if [ ! -s "$out" ] && [ -s "$out"".1" ]; then
        printf '%s/%s' "$(cat "$out"".1")" "$(basename "$path")" > "$out"
    fi
    rm -f "$out"".1"
elif [ "$directory" = "1" ]; then
    if [ ! -s "$out" ] && [ -s "$out"".1" ]; then
        cat "$out"".1" > "$out"
        rm "$out"".1"
    else
        rm "$out"".1"
    fi
fi
