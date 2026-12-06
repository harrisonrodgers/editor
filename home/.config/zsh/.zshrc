## FIRST ###############################################################################################################

# Nix
source ~/.local/state/nix/profile/etc/profile.d/nix.sh # nix keeps its profile in XDG_STATE_HOME (see the Dockerfile)
# nix's ncurses misses the system terminfo, where rex's xterm-rex is; the trailing ":" keeps its own path too
export TERMINFO_DIRS="/usr/share/terminfo:"

########################################################################################################################

# Editor defaults
export EDITOR='nvim'
export VISUAL='nvim'

# Set XDG Base Directory Specification
export XDG_CONFIG_HOME="${HOME}/.config"
export XDG_CACHE_HOME="${HOME}/.cache"
export XDG_STATE_HOME="${HOME}/.local/state"
export XDG_DATA_HOME="${HOME}/.local/share"
export XDG_BIN_HOME="${HOME}/.local/bin"

typeset -U path # keep PATH entries unique, so nested shells (tmux, subshells) don't stack duplicates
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

# Repo: cd to a path or repo name under /sandbox/${USER}/repos, picking with fzf when there are no args or several
# matches
,r() {
    local repos="/sandbox/${USER}/repos" repo
    local -a repo_paths=( $(_comma_r_paths) ) matches
    if [[ -n $1 && -d "$repos/$1" ]]
    then
        repo=$1
    else
        matches=( ${(M)repo_paths:#*/$1} )
        (( ${#matches} )) || matches=( $repo_paths )
        repo="$(print -l -- $matches | fzf --select-1 --exit-0 --query "$1" --prompt 'repo> ')" || {
            (( $? == 1 )) && echo "No such repo: $1" >&2
            return 1
        }
    fi
    cd "$repos/$repo" || return 1
    ,ca &>/dev/null || true  # best-effort env activation, silently skipped if unsupported
}

_comma_r_paths() {
    local repos="/sandbox/${USER}/repos"
    local -a repo_dirs=( $repos/(bitbucket|gitlab|github)/*/*(N/) $repos/local/*(N/) )
    print -l -- ${repo_dirs#$repos/}
}

_comma_r() {
    local -a repos=( $(_comma_r_paths) )
    compadd -U -- ${(M)repos:#*${PREFIX}*}
}
compdef _comma_r ,r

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
        # micromamba env remove -n "$env_name" # use rm instead to avoid complaint if non-existant
        rm -rf "${MAMBA_ROOT_PREFIX:?}/envs/${env_name:?}" 2>/dev/null
        micromamba create -n "$env_name" python=3.12 invoke jinja2 pyyaml --yes --quiet
        micromamba activate "$env_name"
        inv bootstrap develop hooks
        rehash
        # micromamba clean --packages --tarballs --force-pkgs-dirs --yes --quiet
    fi
}

# Claude
,claude_f()  { command claude --model fable "$@" }
,claude_ff() { command claude --model fable --advisor fable "$@" }
,claude_o()  { command claude --model opus "$@" }
,claude_oo() { command claude --model opus --advisor opus "$@" }
,claude_of() { command claude --model opus --advisor fable "$@" }
,claude_s()  { command claude --model sonnet "$@" }
,claude_so() { command claude --model sonnet --advisor opus "$@" }
,claude_sf() { command claude --model sonnet --advisor fable "$@" }
,claude_h()  { command claude --model haiku "$@" }

# FZF
source ~/.config/zsh/fzf/completion.zsh
source ~/.config/zsh/fzf/key-bindings.zsh
export FZF_DEFAULT_COMMAND="rg --files --hidden --glob '!.git'" # hidden files, but not git's internals
# --no-height
# Colors: the terminal's own (16 ANSI colors, -1 = its default fg/bg), so fzf follows the terminal theme. The selected
# row is in reverse video across the full width (--highlight-line); matches are bold. The scrollbar is a heavy line in
# the text color, also beside previews (by default a thin, dim line in the border color, faint in some themes). The
# gutter (the left column with the pointer and marks) is blank, pointer included (the reversed row marks the current
# line): its default "▌" in the text color is a solid bar, black in light themes and white in dark ones. fzf requires
# the column to be 1 wide, so it cannot be removed.
export FZF_DEFAULT_OPTS="
  --height=~66%
  --layout=reverse
  --highlight-line
  --scrollbar=┃┃
  --gutter=' '
  --pointer=' '
  --color=16,fg:-1,bg:-1,hl:-1:bold,fg+:-1:reverse,bg+:-1,hl+:-1:bold:reverse,gutter:-1
  --color=header:4,info:2,prompt:2,pointer:6,marker:6,spinner:6,scrollbar:-1:regular,preview-scrollbar:-1:regular"
export FZF_ALT_C_OPTS="--preview 'tree -C {} | head -200'"
export FZF_CTRL_R_OPTS="--preview 'echo {}' --preview-window down:hidden:wrap --bind '?:toggle-preview'"
export FZF_CTRL_T_OPTS="--preview '((test -f {} && bat --color always {}) || tree -C {}) 2> /dev/null | head -200'"

## Tab completion UI (load after compinit, before syntax highlighting)
# carapace: a binary with its own completers (git, docker, kubectl, ...) shown in zsh's own menu (the `menu` zstyle above);
#           commands it doesn't know keep their zsh completions
# fzf-tab:  zsh's completers shown in fzf
completion_ui=carapace
if [[ $completion_ui == carapace ]]; then
    source <(carapace _carapace zsh)
else
    source "${XDG_STATE_HOME}/nix/profile/share/fzf-tab/fzf-tab.plugin.zsh"
fi
unset completion_ui

zstyle ':completion:*:descriptions' format '[%d]'
# do not sort git checkout or commit
zstyle ":completion:*:git-checkout:*" sort false
zstyle ":completion:*:git-commit:*" sort false
# list local branch names newest-commit first, and keep that order in the completion menu
zstyle ':completion:*:branchrefs' command "git for-each-ref --sort=-committerdate --format='%(refname)' refs/heads"
zstyle ':completion:*:git-switch:*' sort false
# git checkout lists heads via the 'headrefs' tag (shared by local and remote heads), so append a sort instead of replacing it
_git_refs_newest_first() { "$@" --sort=-committerdate }
zstyle ':completion:*:headrefs' command -_git_refs_newest_first
zstyle ':completion:*' list-colors ${(s.:.)LS_COLORS}
# fzf-tab colors: the terminal's own ANSI colors (fzf-tab's defaults are bright colors meant for dark terminals).
# Plain candidates get the terminal's default fg. Group headers/candidates are colored by group number (1st group gets
# the 1st color, ...) and fzf-tab does not wrap around: groups past the end of the list get no color. So groups 1-6 are
# the 6 ANSI hues (blue first) and groups 7-12 their bright variants (ANSI 9-14, often near-copies of 1-6).
# Every escape starts with 0; (reset) because fzf carries ANSI state over from the previous line, so an unreset bold or
# color would leak into the following lines.
zstyle ':fzf-tab:*' default-color $'\033[0;39m'
() {
  local -a sgr=(34 32 33 35 31 36 94 92 93 95 91 96) # blue green yellow magenta red cyan, then the bright ones
  local -a colors
  local c
  for c in $sgr; do colors+=($'\033[0;'$c'm'); done
  zstyle ':fzf-tab:*' group-colors "${colors[@]}"
}
# fzf-tab clears FZF_DEFAULT_OPTS by default, which drops the --color settings above (the selected row and gutter then
# fall back to fzf's own, dark-looking colors); its own --height/--layout flags still win over ours
zstyle ':fzf-tab:*' use-fzf-default-opts yes
# NO_CASE_GLOB lets completion insert a capital from a match (`pre` -> `preD` with PRED-* and prediction_* dirs);
# fzf's smart case would then match case-sensitively and show nothing, so ignore case like the completion does.
# --no-highlight-line: the selected candidate is reversed only under its text, not across the rest of the row.
zstyle ':fzf-tab:*' fzf-flags -i --no-highlight-line
# give a preview of directory by eza when completing cd
zstyle ':fzf-tab:complete:cd:*' fzf-preview 'eza -1 --color=always $realpath'

## Atuin: ctrl-r history search (after the fzf key bindings, so it takes over their ctrl-r)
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
