## FIRST ###############################################################################################################

# Nix
source ~/.local/state/nix/profile/etc/profile.d/nix.sh # nix keeps its profile in XDG_STATE_HOME (see the Dockerfile)
# nix's ncurses misses the system terminfo, where rex's xterm-rex is; the trailing ":" keeps its own path too
export TERMINFO_DIRS="/usr/share/terminfo:"

########################################################################################################################

# Editor defaults
export EDITOR='nvim'
export VISUAL='nvim'

# Opt out of telemetry in tools that honour the convention (https://consoledonottrack.com)
export DO_NOT_TRACK=1
export DISABLE_TELEMETRY=1

# Set XDG Base Directory Specification
export XDG_CONFIG_HOME="${HOME}/.config"
export XDG_CACHE_HOME="${HOME}/.cache"
export XDG_STATE_HOME="${HOME}/.local/state"
export XDG_DATA_HOME="${HOME}/.local/share"
export XDG_BIN_HOME="${HOME}/.local/bin"

typeset -U path # keep PATH entries unique, so nested shells don't stack duplicates
path=("${XDG_BIN_HOME}" $path) # assign via the array: assigning the PATH string would bypass the uniqueness

# Use XDG Base Directory Specification: https://wiki.archlinux.org/title/XDG_Base_Directory
export INPUTRC="${XDG_CONFIG_HOME}/readline/inputrc"
export MYPY_CACHE_DIR="${XDG_CACHE_HOME}/mypy"
export RUFF_CACHE_DIR="${XDG_CACHE_HOME}/ruff"
export PYTHONPYCACHEPREFIX="${XDG_CACHE_HOME}/python"
export LESSHISTFILE="${XDG_STATE_HOME}/less/history"
export PYTHON_HISTORY="${XDG_STATE_HOME}/python/history"
export SQLITE_HISTORY="${XDG_STATE_HOME}/sqlite/history"
export RUMDL_CACHE_DIR="${XDG_CACHE_HOME}/rumdl" # else `rumdl fmt` (nvim's format on save) writes .rumdl_cache/ into the project
export ANSIBLE_HOME="${XDG_DATA_HOME}/ansible"   # else ansible-lint creates ~/.ansible
export ATUIN_CONFIG_DIR="${XDG_CONFIG_HOME}/atuin" # else atuin uses ~/.atuin (its config sets data_dir to ~/.local/share)
export WGETRC="${XDG_CONFIG_HOME}/wget/wgetrc"    # moves wget's HSTS cache (~/.wget-hsts) to ~/.local/state

# Create the base dirs, plus the parent dirs of the history files above (less/python/sqlite will not create them)
mkdir -p \
    "${XDG_CONFIG_HOME}" \
    "${XDG_CACHE_HOME}" \
    "${XDG_DATA_HOME}" \
    "${XDG_BIN_HOME}" \
    "${XDG_CACHE_HOME}"/{zsh,mypy,ruff,python} \
    "${XDG_STATE_HOME}"/{zsh,less,python,sqlite}

# GNU ls: use dircolors if available
if command -v dircolors >/dev/null 2>&1; then
    eval "$(dircolors -b ~/.dircolors 2>/dev/null || dircolors -b)"
    # The default dircolors with a few overrides (ANSI colors, so the terminal theme sets the real colors)
    export LS_COLORS="$LS_COLORS:ow=1;7;34:st=30;44:su=30;41"
fi

# Colorized output
alias ls='ls --color=auto'
alias dir='dir --color=auto'
alias vdir='vdir --color=auto'
alias grep='grep --color=auto'
alias fgrep='fgrep --color=auto'
alias egrep='egrep --color=auto'

# Terminal behavior
stty -ixon 2>/dev/null # Disable XON/XOFF flow control (Ctrl+S/Ctrl+Q) so Ctrl+S can be used for forward history search

# History behavior
export HISTFILE="${XDG_STATE_HOME}/zsh/history"
export HISTSIZE=10000        # Keep 10k entries in memory
export SAVEHIST=$HISTSIZE    # Save the same number to HISTFILE
setopt HIST_IGNORE_DUPS      # Ignore duplicate commands
setopt HIST_IGNORE_ALL_DUPS  # Remove older duplicate entries
setopt HIST_REDUCE_BLANKS    # Remove extra spaces before saving
setopt HIST_SAVE_NO_DUPS     # Don't save command if it's already in history
setopt HIST_FIND_NO_DUPS     # Don't find duplicates in reverse-i-search
setopt SHARE_HISTORY         # Share history between sessions
#setopt APPEND_HISTORY       # Append to history file on exit
#setopt INC_APPEND_HISTORY   # Append immediately, not just on exit
setopt EXTENDED_HISTORY      # Save timestamp with history
setopt INTERACTIVE_COMMENTS  # Allow comments (#) in interactive shells.

# Warn about background jobs before exit
setopt CHECK_JOBS

# Enable recursive globbing (**)
setopt GLOB_STAR_SHORT

# Allow case-insensitive globbing
setopt NO_CASE_GLOB

# Prompt
export STARSHIP_CONFIG="${XDG_CONFIG_HOME}/starship/starship.toml"
eval "$(starship init zsh)"

# Completion
autoload -Uz compinit                              # load then initialize completion system
zstyle ':completion:*' menu yes select             # the first tab opens the arrow-key menu (long lists scroll in it, no "see all?" question)
zstyle ':completion::complete:*' gain-privileges 1 # autocompletion of privileged environments in privileged commands
zstyle ':completion:*' cache-path "${XDG_CACHE_HOME}/zsh/zcompcache" # set cache file location
setopt COMPLETE_ALIASES                            # autocompletion of command line switches for aliases
compinit -d "${XDG_CACHE_HOME}/zsh/zcompdump"

# Keys
bindkey -e                  # Enable emacs mode (should be default) to permit Control+R for reverse history search
bindkey "\e[3~" delete-char # Bind delete key to delete-char function as some terminals do not map it correctly by default

# Muscle Memory
alias vim='nvim'
alias ls='eza --git --binary'
alias cat='bat'

# Less/man colors (ANSI indices, so the terminal theme sets the real colors)
export LESS_TERMCAP_mb=$'\e[1;32m'    # blink -> bold green
export LESS_TERMCAP_md=$'\e[1;32m'    # bold (headings, options) -> bold green
export LESS_TERMCAP_me=$'\e[0m'       # end bold/blink
export LESS_TERMCAP_so=$'\e[7m'       # standout (status line, search hits) -> reverse video
export LESS_TERMCAP_se=$'\e[0m'       # end standout
export LESS_TERMCAP_us=$'\e[4;31m'    # underline (arguments) -> underlined red
export LESS_TERMCAP_ue=$'\e[0m'       # end underline

########################################################################################################################

# Less colors (source code highlighting, warning it may be slow so use `less -L` to disable)
export LESSOPEN="| bat --color=always %s"
export LESS='-R --mouse --wheel-lines=5 --quit-if-one-screen'

# Direnv (applies .envrc when cd'ing into a folder)
eval "$(direnv hook zsh)"

# sqruff (SQL lint + format) only reads a config file in the directory it runs in. When there is none (.sqruff,
# .sqruff.ini, sqruff.toml, .sqlfluff, pyproject.toml [tool.sqruff]), use ~/.config/sqruff/.sqruff (postgres, line
# length 120: the same one nvim uses) and say so on stderr. Left alone: --config given, `sqruff lsp` (its server
# ignores --config), --help / --version.
sqruff() {
    local user_config="${XDG_CONFIG_HOME}/sqruff/.sqruff"
    if [[ ! -f "$user_config" || " $* " == *" --config"* || "$1" == (lsp|-h|--help|-V|--version) ]] \
        || [[ -f .sqruff || -f .sqruff.ini || -f sqruff.toml || -f .sqlfluff ]] \
        || { [[ -f pyproject.toml ]] && grep -q '^\[tool\.sqruff' pyproject.toml; }
    then
        command sqruff "$@"
    else
        print -u2 "sqruff: no sqruff config in this directory, using --config ${user_config/#$HOME/~}"
        command sqruff --config "$user_config" "$@"
    fi
}

# git: ask y/N before `git commit` on master/main, or `git push` to master/main (where a refspec such as `main` or
# `HEAD:main` points, else the current branch). Skip it with `command git`.
git() {
    if [[ $1 == (commit|push) ]]
    then
        local branch="$(command git symbolic-ref --short -q HEAD)" ref target
        local -a refspecs=(${${@:2}:#-*})  # remote, then refspecs
        refspecs=("${refspecs[@]:1}")
        [[ $1 == commit || ${#refspecs} == 0 ]] && refspecs=(HEAD)
        for ref in "${refspecs[@]}"
        do
            ref="${${${ref#+}##*:}#refs/heads/}"  # destination: after the last ':', without refs/heads/
            [[ $ref == HEAD ]] && ref=$branch
            [[ $ref == (master|main) ]] && target=$ref
        done
        if [[ -n $target ]]
        then
            read -q "?Git $1 on '$target'? [y/N] " || { print; return 1 }
            print
        fi
    fi
    command git "$@"
}

# Repo: pick a git repo (under /sandbox/${USER}/repos or /host) with `tv git-repos`, cd into it and activate its env.
# The args are the starting query (fuzzy); a query that leaves one repo goes straight there.
,r() {
    local repo
    repo="$(tv git-repos --inline --select-1 --input "$*")" && [[ -n $repo ]] || return 1
    cd "$repo" || return 1
    ,ca &>/dev/null || true  # best-effort env activation, silently skipped if unsupported
}

# Conda
,c() {
    micromamba "$@"
}

# Conda: Activate
,ca() {
    micromamba deactivate
    micromamba activate "${PWD:t}"
    rehash
}

# Conda: Recreate
,cr() {
    if ! test -f tasks.py
    then
        echo "Not a supported repo, no tasks.py found."
        return 1
    else
        local env_name="${PWD:t}"
        micromamba deactivate
        # micromamba env remove -n "$env_name" # use rm instead to avoid complaint if non-existent
        rm -rf "${MAMBA_ROOT_PREFIX:?}/envs/${env_name:?}" 2>/dev/null
        micromamba create -n "$env_name" python=3.12 invoke jinja2 pyyaml --yes --quiet
        micromamba activate "$env_name"
        inv bootstrap develop hooks
        rehash
        # micromamba clean --packages --tarballs --force-pkgs-dirs --yes --quiet
    fi
}

# Claude
# Unset the telemetry opt-outs: /advisor needs the feature flags they turn off. CLAUDE_ADVISOR tells the status line
# about --advisor, which isn't in its JSON.
,claude_f()  { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY claude --model fable "$@" }
,claude_ff() { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY CLAUDE_ADVISOR=fable claude --model fable --advisor fable "$@" }
,claude_o()  { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY claude --model opus "$@" }
,claude_oo() { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY CLAUDE_ADVISOR=opus claude --model opus --advisor opus "$@" }
,claude_of() { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY CLAUDE_ADVISOR=fable claude --model opus --advisor fable "$@" }
,claude_s()  { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY claude --model sonnet "$@" }
,claude_so() { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY CLAUDE_ADVISOR=opus claude --model sonnet --advisor opus "$@" }
,claude_sf() { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY CLAUDE_ADVISOR=fable claude --model sonnet --advisor fable "$@" }
,claude_h()  { env -u DO_NOT_TRACK -u DISABLE_TELEMETRY claude --model haiku "$@" }

## Carapace: tab completion (after compinit). A binary with its own completers (git, docker, kubectl, ...), shown in
# zsh's own menu (the `menu` zstyle above); commands it doesn't know keep their zsh completions.
source <(carapace _carapace zsh)

zstyle ':completion:*:descriptions' format '[%d]'
zstyle ':completion:*' list-colors ${(s.:.)LS_COLORS}

## Television: ctrl-t picks with tv, its channel chosen from the command line (`cd` dirs, `git switch` branches, `nvim`
# git repos, else files; see [shell_integration] in `tv`'s config). It also binds ctrl-r, so load it before atuin, which
# then takes ctrl-r back (tv's config can't unbind a key).
source <(tv init zsh)

## Atuin: ctrl-r history search
# --disable-up-arrow: the up arrow keeps stepping through history as usual
# --disable-ai: don't bind `?` at the start of the line to Atuin AI
source <(atuin init zsh --disable-up-arrow --disable-ai)

## Micromamba
# The hook output is static text, but generating it runs the binary (~15 ms), so cache it and source the file (~1 ms).
# micromamba is pinned by the image so the cache is never invalidated; delete it to regenerate (e.g. after an upgrade,
# as the hook embeds the binary's nix store path).
micromamba_hook="${XDG_CACHE_HOME}/zsh/micromamba-hook.zsh"
if [[ ! -s "$micromamba_hook" ]]; then
    micromamba shell hook --shell zsh >| "$micromamba_hook"
fi
source "$micromamba_hook"
unset micromamba_hook

## LAST ################################################################################################################

## Syntax (highlighting of commands in the prompt, spot syntax errors before running) PLACE NEAR END OF .zshrc
source "${XDG_STATE_HOME}/nix/profile/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
