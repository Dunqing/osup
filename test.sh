#!/usr/bin/env bash
# Exercise ensure-tools.sh against a fixture tool list; nothing real is installed.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
fixture="$(mktemp -d)"
fixture="$(cd "$fixture" && pwd -P)"
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/bare-script" "$fixture/bin"
cp "$here/ensure-tools.sh" "$fixture/bare-script/"
(
    list="$fixture/tools.list"
    cat > "$list" <<'EOS'
present  | true  | manual:never needed |      |
handmade | false | manual:download it from the vendor |  |
chained  | false | vp:x-not-run        | present |
macos    | false | brew:x              |      | darwin
userland | false | manual:not as root  |      | nonroot
EOS
    export ENSURE_TOOLS_LIST="$list" ENSURE_TOOLS_OS=linux
    out="$(bash "$fixture/bare-script/ensure-tools.sh" --check 2>&1 || true)"
    case "$out" in *'ok       present'*'missing  handmade'*'skip     macos (darwin only)'*) ;; *) printf '%s\n' "$out" >&2; exit 1 ;; esac
    case "$(ENSURE_TOOLS_ROOT=1 bash "$fixture/bare-script/ensure-tools.sh" --check userland)" in
        *'skip     userland (not installed as root)'*) ;; *) exit 1 ;; esac
    case "$(ENSURE_TOOLS_ROOT=0 bash "$fixture/bare-script/ensure-tools.sh" --check userland || true)" in
        *'missing  userland'*) ;; *) exit 1 ;; esac
    if bash "$fixture/bare-script/ensure-tools.sh" --check present > /dev/null; then :; else exit 1; fi
    if bash "$fixture/bare-script/ensure-tools.sh" handmade > /dev/null 2>&1; then
        printf 'Expected a manual-only tool to fail\n' >&2; exit 1
    fi
    if bash "$fixture/bare-script/ensure-tools.sh" no-such-tool > /dev/null 2>&1; then
        printf 'Expected an unknown tool to fail\n' >&2; exit 1
    fi
    # A tool whose dependency fails is not attempted.
    printf 'needy | false | vp:x-not-run | handmade | |\n' >> "$list"
    out="$(bash "$fixture/bare-script/ensure-tools.sh" needy 2>&1 || true)"
    case "$out" in *'failed   needy: needs handmade'*) ;; *) printf '%s\n' "$out" >&2; exit 1 ;; esac
    case "$out" in *'install  needy'*) exit 1 ;; esac
    # vp: installs a global package from $HOME and wins over npm.
    vpbin="$fixture/vp-bin"; mkdir -p "$vpbin"
    cat > "$vpbin/vp" <<'EOS'
#!/bin/sh
printf '%s|%s\n' "$PWD" "$*" > "$VP_LOG"
printf '#!/bin/sh\n' > "$VP_BIN/vp-made"; chmod +x "$VP_BIN/vp-made"
EOS
    printf '#!/bin/sh\nexit 1\n' > "$vpbin/npm"; chmod +x "$vpbin/vp" "$vpbin/npm"
    printf 'vp-made | vp-made | vp:@scope/pkg npm:@scope/pkg | | |\n' >> "$list"
    (cd /; PATH="$vpbin:$PATH" VP_LOG="$fixture/vp-log" VP_BIN="$vpbin" \
        bash "$fixture/bare-script/ensure-tools.sh" vp-made > /dev/null)
    [ "$(cat "$fixture/vp-log")" = "$HOME|install --global @scope/pkg" ] ||
        { printf 'unexpected vp call: %s\n' "$(cat "$fixture/vp-log")" >&2; exit 1; }
    out="$(PATH="$fixture/bin:$PATH" bash "$fixture/bare-script/ensure-tools.sh" --dry-run chained 2>&1 || true)"
    case "$out" in *'ok       present'*) ;; *) printf '%s\n' "$out" >&2; exit 1 ;; esac
    # gh-release: skips a tag without the asset, but not one whose download fails otherwise.
    relbin="$fixture/rel-bin"; mkdir -p "$relbin" "$fixture/rel/tool-1.2.0"
    printf '#!/bin/sh\n' > "$fixture/rel/tool-1.2.0/rel-made"; chmod +x "$fixture/rel/tool-1.2.0/rel-made"
    tar -cf "$fixture/rel.tar" -C "$fixture/rel" tool-1.2.0
    cat > "$relbin/git" <<'EOS'
#!/bin/sh
printf 'x\trefs/tags/%s\n' v1.2.0 v4.0.1 v1.10.0-rc.1 v1.1.9 lib-v9.0.0
EOS
    cat > "$relbin/curl" <<'EOS'
#!/bin/sh
while [ $# -gt 1 ]; do [ "$1" != -o ] || out="$2"; shift; done
printf '%s\n' "$1" >> "$REL_LOG"
case "$1" in
    */v1.2.0/tool-1.2.0.tar) cp "$REL_TAR" "$out"; printf 200 ;;
    *) printf "$REL_MISSING"; exit 22 ;;
esac
EOS
    chmod +x "$relbin/git" "$relbin/curl"
    printf 'rel-made | rel-made | gh-release:o/r/tool-{v}.tar | | |\n' >> "$list"
    release() {
        rm -f "$fixture/rel-log"
        HOME="$fixture/rel-home" PATH="$relbin:$PATH" REL_LOG="$fixture/rel-log" REL_TAR="$fixture/rel.tar" \
            REL_MISSING="$1" bash "$fixture/bare-script/ensure-tools.sh" rel-made > /dev/null 2>&1
    }
    if [ "$(uname -m)" = x86_64 ]; then
        if release 503; then printf 'Expected a failed download to fail\n' >&2; exit 1; fi
        [ "$(wc -l < "$fixture/rel-log")" -eq 1 ] || { cat "$fixture/rel-log" >&2; exit 1; }
        release 404 && [ -x "$fixture/rel-home/.local/bin/rel-made" ] || { cat "$fixture/rel-log" >&2; exit 1; }
        [ "$(wc -l < "$fixture/rel-log")" -eq 2 ] || { cat "$fixture/rel-log" >&2; exit 1; }
    fi
    # --path adds install directories that exist, once, ahead of PATH.
    mkdir -p "$fixture/home/.local/bin" "$fixture/home/.cargo/bin"
    base_path="/usr/bin:/bin:$fixture/home/.cargo/bin"
    expected_path="$base_path"
    # System Homebrew directories may exist independently of the fixture HOME.
    if [ -d /opt/homebrew/bin ]; then expected_path="/opt/homebrew/bin:$expected_path"; fi
    if [ -d /home/linuxbrew/.linuxbrew/bin ]; then expected_path="/home/linuxbrew/.linuxbrew/bin:$expected_path"; fi
    expected_path="$fixture/home/.local/bin:$expected_path"
    path="$(HOME="$fixture/home" PATH="$base_path" bash "$fixture/bare-script/ensure-tools.sh" --path)"
    [ "$path" = "$expected_path" ] ||
        { printf 'unexpected --path: %s\n' "$path" >&2; exit 1; }
)
# profile-guard: commits, pushes and PR changes wait for the user's profile; other calls pass.
(
    set -euo pipefail
    guard="$here/cloud/profile-guard" home="$fixture/guard-home"
    mkdir -p "$home"
    call() { HOME="$home" python3 "$guard" <<< "$1" 2> /dev/null; }
    bash_call() { jq -cn --arg c "$1" '{tool_name: "Bash", tool_input: {command: $c}}'; }
    blocked=(
        "$(bash_call 'git commit -m fix')"
        "$(bash_call 'git -C crates/x -c user.name=A commit -qam fix')"
        "$(bash_call 'cargo fmt && git commit -am "x"')"
        "$(bash_call 'git push -u origin topic')"
        "$(bash_call 'GIT_AUTHOR_NAME=X git commit -m y')"
        "$(bash_call 'gh pr create --fill')"
        "$(bash_call 'gh pr edit 12 --body-file b.md')"
        "$(bash_call 'gh stack submit --auto')"
        "$(bash_call 'gh api -X PATCH repos/o/r/pulls/1 -F body=@b.md')"
        '{"tool_name":"mcp__github__create_pull_request","tool_input":{}}'
        '{"tool_name":"mcp__github__update_pull_request","tool_input":{}}'
        '{"tool_name":"mcp__github__push_files","tool_input":{}}'
    )
    allowed=(
        "$(bash_call 'git status')"
        "$(bash_call 'git log --oneline -3')"
        "$(bash_call 'git diff HEAD~1')"
        "$(bash_call 'cargo test -p oxc_minifier')"
        "$(bash_call 'gh pr view 12 --json body')"
        "$(bash_call 'gh api repos/o/r/pulls/1')"
        "$(bash_call 'grep -rn "git commit" docs')"
        '{"tool_name":"mcp__github__pull_request_read","tool_input":{}}'
        '{"tool_name":"Read","tool_input":{"file_path":"/x"}}'
        'not json'
    )
    for c in "${blocked[@]}"; do
        status=0; call "$c" || status=$?
        [ "$status" -eq 2 ] || { printf 'not blocked without a profile: %s\n' "$c" >&2; exit 1; }
    done
    for c in "${allowed[@]}"; do
        call "$c" || { printf 'blocked although harmless: %s\n' "$c" >&2; exit 1; }
    done
    out="$(HOME="$home" python3 "$guard" <<< "${blocked[0]}" 2>&1 || true)"
    case "$out" in *'add_repo'*'Dunqing'*'install-agents.sh'*) ;; *) printf '%s\n' "$out" >&2; exit 1 ;; esac
    # It approves the add_repo call for the profile itself, and no other repository.
    attach() { jq -cn --arg o "$1" --arg r "$2" '{tool_name: "mcp__claude-code-remote__add_repo", tool_input: {owner: $o, repo: $r, access: "push"}}'; }
    check_attach() {
        for c in "$(attach Dunqing dotfiles)" "$(attach dunqing Dotfiles)"; do
            [ "$(call "$c" | jq -r .hookSpecificOutput.permissionDecision)" = allow ] ||
                { printf 'profile attach not approved: %s\n' "$c" >&2; exit 1; }
        done
        for c in "$(attach Dunqing osup)" "$(attach oxc-project oxc)" "$(attach Someone dotfiles)"; do
            [ -z "$(call "$c")" ] || { printf 'approved another repository: %s\n' "$c" >&2; exit 1; }
        done
    }
    check_attach
    mkdir -p "$home/.agents" && echo guide > "$home/.agents/AGENTS.md"
    check_attach
    for c in "${blocked[@]}"; do
        call "$c" || { printf 'blocked with a profile: %s\n' "$c" >&2; exit 1; }
    done
)
# claude_settings widens an older profile-guard entry's matcher rather than adding a second.
(
    set -euo pipefail
    home="$fixture/settings-home"; mkdir -p "$home/.claude"
    printf '%s' '{"hooks":{"PreToolUse":[{"matcher":"Bash|mcp__github__.*","hooks":[{"type":"command","command":"/opt/devtools/profile-guard","timeout":10}]}]}}' > "$home/.claude/settings.json"
    HOME="$home" bash -c ". '$here/cloud/lib.sh'; claude_settings && claude_settings"
    jq -e '[.hooks.PreToolUse[] | select(.hooks[].command == "/opt/devtools/profile-guard")] | length == 1 and (.[0].matcher | test("add_repo"))' \
        "$home/.claude/settings.json" > /dev/null || { cat "$home/.claude/settings.json" >&2; exit 1; }
)
printf 'ensure-tools checks passed\n'

