#!/bin/bash
# Runs every acceptance check of the server work package against a built zweipunkt, which LADYBIRD names.
# Usage: tools/checks/run.sh [CHECK...]   (default: all; names are t4 reattach t5 t6 t7 t8 t9 bands hints eval elements downloads history source control dark blocking sound authentication views popups background activation mock install package)
set -u
. "$(dirname "$0")/common.sh"

FAILED=()

script_check() {
    local name="$1" page_name="$2"
    shift 2
    echo "== $name"
    if "${CLIENT[@]}" --server "$SERVER" --timeout 15 --url "$(page "$page_name")" \
        --script "$CHECKS_DIR/$name.txt" "$@"; then
        echo "$name: ok"
    else
        FAILED+=("$name")
    fi
}

shell_check() {
    echo "== $1"
    bash "$CHECKS_DIR/$1.sh" || FAILED+=("$1")
}

mock_check() {
    echo "== mock"
    local run mock="$TOOLS_DIR/mock-server.py"
    [ -f "$mock" ] || { echo "mock: skipped, no $mock"; return; }
    for run in "" "--zstd" "--shm" "--shm ring"; do
        local options="${run% ring}" client_options=()
        [ "$run" = "--shm" ] && client_options=(--shm)
        [ "$run" = "--shm ring" ] && client_options=(--shm-ring)
        if ! "${CLIENT[@]}" --server "python3 -I $mock --stdio --fps 0 $options" --strict \
            --url mock://page --viewport 320x240@1 --verify-formula 0 ${client_options[@]+"${client_options[@]}"}; then
            FAILED+=("mock $run")
            return
        fi
    done
    python3 -I "$CHECKS_DIR/control-tool.py" || { FAILED+=("mock control-tool"); return; }
    echo "mock: ok"
}

[ $# -eq 0 ] && set -- t4 reattach t5 t6 t7 t8 t9 bands hints eval elements downloads history source control dark blocking sound authentication views popups background activation mock install package
for check in "$@"; do
    case "$check" in
        t4) shell_check t4-handshake ;;
        reattach) shell_check t4-reattach ;;
        t5) script_check t5-frames animate.html --strict ;;
        t6) script_check t6-input input.html --strict ;;
        t7) shell_check t7-encodings ;;
        t8)
            script_check t8-dialogs dialogs.html
            # On Linux the server has no source of locations, and asks for no permission.
            [ "$(uname)" = Darwin ] && script_check t8-location dialogs.html
            ;;
        t9) shell_check t9-hardening ;;
        bands)
            script_check bands tall.html --strict --viewport 4200x4100@1 --encodings raw
            script_check bands tall.html --strict --viewport 4200x4100@1 --encodings zstd,raw
            ;;
        hints) shell_check hints ;;
        eval) shell_check eval ;;
        elements) shell_check elements ;;
        downloads) shell_check downloads ;;
        history) shell_check history ;;
        source) script_check source source.html ;;
        control) shell_check control ;;
        dark) shell_check dark ;;
        blocking) shell_check blocking ;;
        sound) shell_check sound ;;
        authentication) shell_check authentication ;;
        views) shell_check views ;;
        popups) shell_check popups ;;
        background) shell_check background ;;
        activation) shell_check activation ;;
        mock) mock_check ;;
        install)
            echo "== install"
            python3 -I "$CHECKS_DIR/install.py" || FAILED+=("install")
            ;;
        package)
            echo "== package"
            python3 -I "$CHECKS_DIR/package.py" || FAILED+=("package")
            ;;
        *) echo "unknown check $check" >&2; exit 2 ;;
    esac
done

if [ ${#FAILED[@]} -ne 0 ]; then
    echo "FAILED: ${FAILED[*]}" >&2
    exit 1
fi
echo "all checks passed"
