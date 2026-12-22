#!/bin/sh
# Install zweipunkt, the server of ladybird.el, from its releases on GitHub.
#
#   install-zweipunkt.sh [VERSION]
#   install-zweipunkt.sh --newest
#
# It is installed for this user, in a directory named after its version in
# ~/Library/Application Support/zweipunkt on macOS, and in zweipunkt in
# XDG_DATA_HOME, by default ~/.local/share, on Linux.  Without VERSION it is
# the newest release.  Where that version or a newer one is installed, no
# server is downloaded.  The last line printed is the path of the program.
#
# --newest prints the version of the newest release and installs nothing.
#
# This needs curl and a tar that reads xz.  ZWEIPUNKT_RELEASES is the URL of
# the releases, when they are not those of dakra/zweipunkt.

set -eu

releases=${ZWEIPUNKT_RELEASES:-https://github.com/dakra/zweipunkt/releases}

say() {
    printf 'zweipunkt: %s\n' "$*" >&2
}

fail() {
    say "$@"
    exit 1
}

# Print what the releases call this machine.
platform() {
    case "$(uname -s) $(uname -m)" in
        "Darwin arm64")
            echo macos-arm64
            return ;;
        "Linux x86_64")
            # Only glibc has this.
            if getconf GNU_LIBC_VERSION >/dev/null 2>&1; then
                echo linux-x86_64
                return
            fi ;;
    esac
    fail "there is no release for this machine; it has to be built from source," \
         "https://github.com/dakra/zweipunkt"
}

# Download the URL $1 to the file $2, or print it when that is "-".
fetch() {
    command -v curl >/dev/null || fail "curl is not installed, and downloads the server"
    progress=-sS
    if [ "$2" != - ] && [ -t 2 ]; then progress=--progress-bar; fi
    curl -fL "$progress" --connect-timeout 30 --speed-limit 1 --speed-time 30 -o "$2" "$1" || fail "cannot download $1"
}

# Print the version of the newest release, which has to have a server for the platform $1.
newest() {
    sums=$(fetch "$releases/latest/download/SHA256SUMS" -) || exit
    version=$(printf '%s\n' "$sums" | sed -n "s/^.* [ *]zweipunkt-\([0-9.]*\)-$1\.tar\.xz\$/\1/p")
    [ -n "$version" ] || fail "the newest release has no server for $1"
    echo "$version"
}

# Print the SHA-256 checksum of the file $1.
checksum() {
    if command -v sha256sum >/dev/null; then sha256sum; else shasum -a 256; fi <"$1" | cut -d ' ' -f 1
}

# Print the highest of the versions in standard input.
highest() {
    LC_ALL=C sort -t . -k 1,1n -k 2,2n -k 3,3n | tail -n 1
}

# Print the versions installed in the directory $1.
installed() {
    for program in "$1"/[0-9]*/bin/zweipunkt; do
        version=${program%/bin/zweipunkt}
        version=${version##*/}
        case $version in
            *[!0-9.]*) ;;
            *) if [ -x "$program" ]; then echo "$version"; fi ;;
        esac
    done
}

main() {
    case ${1-} in
        --newest)
            platform=$(platform) || exit
            newest "$platform"
            return ;;
        "")
            platform=$(platform) || exit
            wanted=$(newest "$platform") || exit ;;
        *[!0-9.]* | .* | *. | *..*)
            fail "$1 is not a version" ;;
        *)
            wanted=$1 ;;
    esac

    if [ "$(uname -s)" = Darwin ]; then
        directory="$HOME/Library/Application Support/zweipunkt"
    else
        case ${XDG_DATA_HOME-} in
            /*) directory=${XDG_DATA_HOME%/}/zweipunkt ;;
            *) directory=$HOME/.local/share/zweipunkt ;;
        esac
    fi

    # An installation that was killed leaves its directory; one that runs needs its own for minutes.
    if [ -d "$directory" ]; then
        find "$directory/" -maxdepth 1 -type d -name 'new-*' -mmin +60 -exec rm -rf {} + 2>/dev/null || :
    fi

    there=$(installed "$directory" | highest)
    if [ -n "$there" ] && [ "$(printf '%s\n' "$wanted" "$there" | highest)" = "$there" ]; then
        say "version $there is installed"
        printf '%s\n' "$directory/$there/bin/zweipunkt"
        return
    fi
    if [ -e "$directory/$wanted" ]; then
        fail "$directory/$wanted has no program; delete it and try again"
    fi

    platform=$(platform) || exit
    name=zweipunkt-$wanted-$platform
    say "downloading $name"
    sums=$(fetch "$releases/download/v$wanted/SHA256SUMS" -) || exit
    sum=$(printf '%s\n' "$sums" | sed -n "s/^\([0-9a-f]*\) [ *]$name\.tar\.xz\$/\1/p")
    [ -n "$sum" ] || fail "the release $wanted has no server for $platform"

    # The server keeps its profiles there too.
    (umask 077 && mkdir -p "$directory")
    new=$(mktemp -d "$directory/new-XXXXXX")
    trap 'rm -rf "$new"' EXIT
    trap 'exit 1' HUP INT TERM
    fetch "$releases/download/v$wanted/$name.tar.xz" "$new/$name.tar.xz"
    [ "$(checksum "$new/$name.tar.xz")" = "$sum" ] ||
        fail "the checksum of $name.tar.xz is not that of the release"
    tar -xf "$new/$name.tar.xz" -C "$new" || fail "cannot unpack $name.tar.xz"
    "$new/$name/bin/zweipunkt" --version >/dev/null || fail "$name does not run here"
    # Moved into $directory it does not get into a directory that is there under its name.
    mv "$new/$name" "$new/$wanted"
    if ! mv -f "$new/$wanted" "$directory/" 2>/dev/null &&
            ! [ -x "$directory/$wanted/bin/zweipunkt" ]; then
        fail "cannot move $wanted to $directory"
    fi
    say "version $wanted is installed"
    printf '%s\n' "$directory/$wanted/bin/zweipunkt"
}

# In a function, so that a download of this script that breaks off runs nothing.
main "$@"
