# Source from Bash or Zsh. Each source adds that checkout to this shell session.
if [ -n "${ZSH_VERSION-}" ]; then
    eval '_project_completion_source=${(%):-%x}'
elif [ -n "${BASH_VERSION-}" ]; then
    _project_completion_source=${BASH_SOURCE[0]}
else
    return
fi
typeset -a _project_completion_roots
_project_completion_root=$(CDPATH='' cd -- "$(dirname -- "$_project_completion_source")/.." >/dev/null && pwd -P)
_project_completion_roots+=("$_project_completion_root")
unset _project_completion_source

_project_completion_build_dir()
{
    local command_path=$1 directory
    case "$command_path" in
        */*) ;;
        *) command_path=$(command -v "$command_path") || return 1 ;;
    esac
    directory=$(CDPATH='' cd -- "$(dirname -- "$command_path")" >/dev/null && pwd -P) || return 1
    local root
    for root in "${_project_completion_roots[@]}"; do
        if [ "$directory" = "$root" ] && [ -f "$directory/build.cmake" ]; then
            printf '%s\n' "$directory"
            return
        fi
    done
    return 1
}

_project_completion_make_dir()
{
    local directory destination root
    directory=$(pwd -P)
    while [ "$#" -gt 0 ]; do
        case "$1" in
            -C|--directory)
                shift
                [ "$#" -gt 0 ] || return 1
                destination=$1
                ;;
            -C?*) destination=${1#-C} ;;
            --directory=*) destination=${1#*=} ;;
            -f|-f?*|--file*|--makefile*) return 1 ;;
            *) shift; continue ;;
        esac
        directory=$(CDPATH='' cd -- "$directory" >/dev/null && CDPATH='' cd -- "$destination" >/dev/null && pwd -P) || return 1
        shift
    done
    for root in "${_project_completion_roots[@]}"; do
        if { [ "$directory" = "$root" ] || [ "$directory" = "$root/linux" ]; } &&
            [ -f "$directory/Makefile" ]; then
            printf '%s\n' "$directory"
            return
        fi
    done
    return 1
}

_project_completion_candidates()
{
    local launcher=$1 directory=$2 fragment=$3
    if [ "$launcher" = make ]; then
        MAKEFLAGS='' MFLAGS='' MAKEFILES='' command make --no-print-directory -s -C "$directory" \
            completion-list PROFILE=debug CROSS_COMPILE= LLVM=0 2>/dev/null |
            awk -v prefix="$fragment" 'index($0, prefix) == 1'
    else
        "$directory/build.sh" --completion-list "$fragment" 2>/dev/null
    fi
}

_project_completion_path_option()
{
    case "$1" in
        BARE_SOURCE|BARE_OUTPUT|BINUTILS|SYSROOT|KDIR|WSL_DIR|VCTOOLS|WINSDK) return 0 ;;
        *) return 1 ;;
    esac
}

if [ -n "${ZSH_VERSION-}" ]; then
    if ! type compdef >/dev/null 2>&1; then
        autoload -Uz compinit
        compinit -D
    fi

    # The Zsh completion widget supplies words, CURRENT and PREFIX.
    # shellcheck disable=SC2154
    _project_zsh_completion()
    {
        local launcher=${words[1]##*/} directory fragment=$PREFIX
        if [ "$launcher" = make ]; then
            local index
            local -a prior=()
            for ((index = 2; index < CURRENT; index++)); do
                prior+=("${words[index]}")
            done
            directory=$(_project_completion_make_dir "${prior[@]}") || { _make; return; }
        else
            directory=$(_project_completion_build_dir "${words[1]}") || { _files; return; }
        fi
        if [[ "$fragment" = *=* ]] && _project_completion_path_option "${fragment%%=*}"; then
            compset -P '*='
            _files
            return
        fi
        local candidate
        local -a candidates
        while IFS= read -r candidate; do
            candidates+=("$candidate")
        done < <(_project_completion_candidates "$launcher" "$directory" "$fragment")
        compadd -- "${candidates[@]}"
    }
    if [ -f "$_project_completion_root/build.cmake" ]; then
        compdef _project_zsh_completion build.sh ./build.sh
    else
        compdef _project_zsh_completion make
    fi
else
    _project_bash_completion()
    {
        local launcher=${1##*/} fragment=$2 directory equals_prefix='' key=''
        COMPREPLY=()
        if [ "$launcher" = make ]; then
            directory=$(_project_completion_make_dir "${COMP_WORDS[@]:1:COMP_CWORD-1}") ||
                { if declare -F _make >/dev/null; then _make "$@"; fi; return; }
        else
            directory=$(_project_completion_build_dir "$1") || return
        fi

        if [ "$fragment" = = ] && (( COMP_CWORD >= 2 )); then
            equals_prefix=${COMP_WORDS[COMP_CWORD-1]}
        elif (( COMP_CWORD >= 3 )) && [ "${COMP_WORDS[COMP_CWORD-1]}" = = ]; then
            equals_prefix=${COMP_WORDS[COMP_CWORD-2]}=
        fi
        fragment=$equals_prefix$fragment
        key=${fragment%%=*}
        local candidate
        if [[ "$fragment" = *=* ]] && _project_completion_path_option "$key"; then
            while IFS= read -r candidate; do
                candidate=$key=$candidate
                COMPREPLY+=("${candidate#"$equals_prefix"}")
            done < <(compgen -f -- "${fragment#*=}")
            compopt -o filenames 2>/dev/null || :
        else
            while IFS= read -r candidate; do
                COMPREPLY+=("${candidate#"$equals_prefix"}")
            done < <(_project_completion_candidates "$launcher" "$directory" "$fragment")
            if (( ${#COMPREPLY[@]} == 1 )) && [[ "${COMPREPLY[0]}" = *= ]]; then
                compopt -o nospace 2>/dev/null || :
            fi
        fi
    }
    if [ -f "$_project_completion_root/build.cmake" ]; then
        complete -o default -F _project_bash_completion build.sh ./build.sh
    else
        complete -o default -F _project_bash_completion make
    fi
fi
if command -v register-python-argcomplete >/dev/null 2>&1; then
    _project_completion_shell=bash
    if [ -n "@{ZSH_VERSION-}" ]; then
        _project_completion_shell=zsh
    fi
    for _project_cli in runtime.py tools.py; do
        if [ -x "$_project_completion_root/scripts/$_project_cli" ]; then
            eval "$(register-python-argcomplete --shell "$_project_completion_shell" "./scripts/$_project_cli")"
        fi
    done
    unset _project_cli _project_completion_shell
fi
unset _project_completion_root
