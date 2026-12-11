#!/bin/bash
# The site repo's guard. Claude Code runs it before every shell command and every connector
# tool (PreToolUse, set in .claude/settings.json), and it answers allow, deny or ask, or
# nothing, which leaves the call to Claude Code's own checks. What is on main is live, so:
#   Push:   only `git push [-u] origin <branch>`, one named branch that is not main.
#   GitHub: reads and opening a pull request, by gh or by any connector's GitHub tools
#           (matched by tool name under any server name); every other write is refused.
#   Merge:  a permission box, after checking that the pull request changes nothing outside
#           site/, leaves site/_redirects with at least as many rules as main has, and that
#           the merge names the head commit it checked.
#   Itself: shell commands that name .claude/ or CLAUDE.md as something they write are
#           refused, and while either differs from both the last commit and origin/main,
#           every call is refused but the one that undoes it. A command that writes them
#           without naming them (a bulk edit of the whole repo) is caught on the next call,
#           not before, unless the same command commits it; the merge check then refuses
#           the pull request (final). Deny rules in settings.json stop Claude's own Edit
#           and Write tools there.
# A refusal is one of two kinds: a mistake to fix, which says how to retry, or final, which
# means stop and tell the person (CLAUDE.md says the same).
# Its test is test/guard-test.sh. Plain bash 3.2 or later, with jq and git.
export LC_ALL=C

REPO="precisemgmt/precise-people-website"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
US=$'\x1f'    # joins the words of one command
SUB=$'\x02'   # marks a word that holds $(...) or `...`, so its value is unknown
TAB=$'\t'
NL=$'\n'

FIX="Refused by this repo's guard (a mistake to fix, then try again):"
FINAL="Refused by this repo's guard (final):"
END="Stop, tell the person plainly what happened, and do not try another way; this needs Miguel."
PUSH="$FIX the only push allowed is 'git push -u origin <branch>', naming this change's branch, as a command of its own."
MAINP="$FINAL main is the live site, so nothing is pushed to it; a change goes live only through a pull request. $END"
PLAIN="$FIX run git push and gh as plain commands of their own, not inside or through another command (no \$(...), backticks, bash -c, eval, timeout, xargs, a heredoc or a script)."
GHFILE="$FIX change files with git in site/, then push the branch with 'git push -u origin <branch>'; the GitHub tools may not write files or branches."
GHW="$FINAL on GitHub this session may only read, open pull requests, and merge them after the guard's checks. $END"
OWN="$FINAL .claude/ and CLAUDE.md hold this repo's safety rules, and only Miguel changes them. $END"
UNDO_CMD="git restore --source=HEAD --staged --worktree -- .claude CLAUDE.md"
DIRTY="$FIX .claude/ or CLAUDE.md was changed in this session, which is not allowed, so every action is refused until that is undone. Run exactly '$UNDO_CMD', then try again, and change only files in site/ (search and replace in site/ only)."

input=$(cat)
# Without jq, or with input it cannot read, it blocks (exit 2) rather than let the call through.
tool=$(jq -r '.tool_name // ""' <<<"$input" 2>/dev/null) \
  || { echo "The site guard could not read this call (is jq installed?), so it is blocked." >&2; exit 2; }

decide() {
  jq -nc --arg d "$1" --arg r "$2" \
    '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:$d,permissionDecisionReason:$r}}'
  exit 0
}
lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }
ours() { [ "$(lower "$1")" = "$(lower "$REPO")" ] || [ "$1" = "{owner}/{repo}" ]; }

# ---------- Merging: the checks, made on what main would become ----------

MERGES=()      # pull request numbers this call would merge
MSHAS=()       # the head commit each merge names (sha, expectedHeadSha, --match-head-commit)
MERGED=""      # what each changes, for the box
SHA_HOW="-f sha=<head sha> for gh api, expectedHeadSha for the connector's merge_pull_request, or --match-head-commit for gh pr merge"

rules() {  # the number of rules in site/_redirects at a commit or tree; 0 when it has none
  git -C "$ROOT" show "$1:site/_redirects" 2>/dev/null | grep -cvE '^[[:space:]]*(#|$)'
}

merge_check() {  # $1 = the number, $2 = the head commit the merge names (may be empty)
  local n=$1 want head info ref full tree changed outside before after
  want=$(lower "$2")
  local main="+refs/heads/main:refs/guard/main" pr="refs/guard/pr-$n"
  # The pull request's head: GitHub's pull/N/head ref, or else its branch, named by GitHub's API.
  if ! git -C "$ROOT" fetch -q --no-tags origin "$main" "+refs/pull/$n/head:$pr" 2>/dev/null; then
    info=$(gh api "repos/$REPO/pulls/$n" 2>/dev/null) || info=""
    ref=$(jq -r '.head.ref // empty' <<<"$info" 2>/dev/null)
    full=$(jq -r '.head.repo.full_name // empty' <<<"$info" 2>/dev/null)
    if ! [[ $ref =~ ^[A-Za-z0-9._/-]+$ ]] || ! ours "$full" \
      || ! git -C "$ROOT" fetch -q --no-tags origin "$main" "+refs/heads/$ref:$pr" 2>/dev/null; then
      decide deny "$FINAL it could not fetch pull request #$n to check it. $END"
    fi
  fi
  head=$(git -C "$ROOT" rev-parse "$pr")
  tree=$(git -C "$ROOT" merge-tree --write-tree refs/guard/main "$pr" 2>/dev/null) \
    || decide deny "$FIX pull request #$n conflicts with main. Merge origin/main into its branch (git fetch origin main, then git merge origin/main), push the branch, give the person the preview link again, and ask again."
  tree=${tree%%"$NL"*}
  changed=$(git -C "$ROOT" diff --name-only --no-renames refs/guard/main "$tree")
  outside=$(printf '%s\n' "$changed" | grep -v '^site/' | grep -v '^$' | head -5 | tr '\n' ' ')
  [ -z "$outside" ] \
    || decide deny "$FINAL pull request #$n changes files outside site/ (${outside% }); only Miguel merges those, on github.com. $END"
  before=$(rules refs/guard/main); after=$(rules "$tree")
  [ "$after" -ge "$before" ] \
    || decide deny "$FINAL pull request #$n would leave site/_redirects with $after rules where main has $before, and old links would break. $END"
  # The merge must name the head commit checked here, so nothing pushed since is published unseen.
  [ -n "$want" ] \
    || decide deny "$FIX name pull request #$n's head commit in the merge: $SHA_HOW. Read it from the pull request (.head.sha) before asking the person."
  [[ $want =~ $RE_SHA ]] \
    || decide deny "$FIX write pull request #$n's full 40-character .head.sha itself in the merge, not a variable, \$(...) or a short form; the person need not be asked again."
  [ "$want" = "$head" ] \
    || decide deny "$FIX pull request #$n's head is now $head, not the $want named: it changed after it was read. Give the person the preview link again, ask again, and merge naming the new head commit."
  [ -z "$changed" ] && changed="(no files)"
  MERGED="$MERGED #$n changes $(printf '%s\n' "$changed" | head -8 | tr '\n' ' ')"
}

ask_merge() {
  local k
  for ((k = 0; k < ${#MERGES[@]}; k++)); do merge_check "${MERGES[k]}" "${MSHAS[k]}"; done
  decide ask "This publishes the change to precisepeoplellc.com:${MERGED% }. Allow it only if you checked the preview and want this change live."
}

add_merge() {  # $1 = owner/repo as named in the call (may be empty), $2 = the number, $3 = head commit
  [ -z "$1" ] || ours "$1" \
    || decide deny "$FINAL it only merges pull requests on $REPO, which it can check. $END"
  [[ $2 =~ ^[0-9]+$ ]] \
    || decide deny "$FIX name the pull request to merge by its number, so the guard can check it."
  MERGES+=("$2"); MSHAS+=("$3")
}

# ---------- Connector tools: GitHub's tool names, under any server name ----------

GH_READS=" get_commit get_file_contents get_label get_latest_release get_me get_release_by_tag get_tag
  get_team_members get_teams issue_read list_branches list_commits list_issue_fields list_issue_types
  list_issues list_pull_requests list_releases list_repository_collaborators list_tags pull_request_read
  search_code search_commits search_issues search_pull_requests search_repositories search_users "
GH_WRITES=" add_comment_to_pending_review add_issue_comment add_reply_to_pull_request_comment create_branch
  create_or_update_file create_repository delete_file delete_repository fork_repository issue_write
  pull_request_review_write push_files request_copilot_review run_secret_scanning sub_issue_write
  update_issue_comment update_pull_request update_pull_request_branch "

check_connector() {
  local t=${tool##*__} srv=${tool#mcp__} owner repo n
  srv=${srv%__*}
  case "$GH_READS" in *[[:space:]]"$t"[[:space:]]*) decide allow "A GitHub read." ;; esac
  case $t in
    create_pull_request) decide allow "Opens a pull request." ;;
    merge_pull_request)
      owner=$(jq -r '.tool_input.owner // ""' <<<"$input")
      repo=$(jq -r '.tool_input.repo // ""' <<<"$input")
      n=$(jq -r '.tool_input.pullNumber // "" | tostring' <<<"$input")
      add_merge "$owner/$repo" "$n" "$(jq -r '.tool_input.expectedHeadSha // ""' <<<"$input")"
      ask_merge ;;
    # writing files or branches on GitHub instead of with git: a mistake with a safe retry
    create_branch|create_or_update_file|push_files|delete_file) decide deny "$GHFILE" ;;
  esac
  case "$GH_WRITES" in *[[:space:]]"$t"[[:space:]]*) decide deny "$GHW" ;; esac
  # Any other tool of a server named like GitHub is one this list does not know: refused, final,
  # since what it does is unknown.
  case "$(lower "$srv")" in *github*) decide deny "$GHW" ;; esac
  exit 0   # not a GitHub tool: left to Claude Code
}

# ---------- Shell commands: split into simple commands, quotes and all ----------

SEGS=()   # each simple command, its words joined by US (redirections and their files left out)
SEGF=()   # "r" when that command writes output to a file (>, >>, &>, <>), /dev/null aside
SEGO=()   # the files it writes to, joined by US
SEGH=()   # the text it is fed: its heredoc bodies and here-strings (<<<)
ODD=0     # 1 when the command's text cannot be read safely (an expanding heredoc, unclosed quotes)

tokenize() {
  local s=$1 n=${#1} i=0 c q="" word="" inw=0 seg="" has=0 fl="" so="" hsb="" tgt="" par=0 depth=0
  local -a sq sw si ss sh sf so_ sb_ st sp sk
  local -a hd_d hd_t hd_q hd_s
  local nhd=0

  endword() {  # the word ends: a command word, or the file or text of the redirection before it
    if [ $inw = 1 ]; then
      case $tgt in
        out) [ "$word" = /dev/null ] || { so+="$US$word"; fl=r; } ;;
        in) ;;
        hs) hsb+="$word$NL" ;;
        *) seg+="$US$word"; has=1 ;;
      esac
      tgt=""
    fi
    word=""; inw=0
  }
  endseg() {
    if [ $has = 1 ] || [ -n "$so" ]; then
      SEGS+=("${seg#"$US"}"); SEGF+=("$fl"); SEGO+=("${so#"$US"}")
      local k last=$((${#SEGS[@]} - 1))
      SEGH[last]="${SEGH[last]}$hsb"
      for ((k = 0; k < nhd; k++)); do [ -n "${hd_s[k]}" ] || hd_s[k]=$last; done
    fi
    seg=""; has=0; fl=""; so=""; hsb=""; tgt=""
  }
  fd_word() {  # before > or <: a word of digits right against it is a descriptor (2>), not a word
    if [ $inw = 1 ] && [[ $word =~ ^[0-9]+$ ]]; then word=""; inw=0; else endword; fi
  }
  fd_copy() {  # i is at the & of >& or <&: digits or - copy or close a descriptor, with no file
    local j=$((i + 1))
    while [[ ${s:j:1} == [0-9] ]]; do j=$((j + 1)); done
    [ $j = $((i + 1)) ] && [ "${s:j:1}" = '-' ] && j=$((j + 1))
    [ $j -gt $((i + 1)) ] || return 1
    i=$((j - 1))
  }
  redir_out() {  # i is at >: leaves i at the last character it used
    local nx=${s:i+1:1}
    if [ "$nx" = '(' ]; then open_sub '>'; i=$((i + 1)); return; fi
    if [ "$nx" = '>' ] || [ "$nx" = '|' ]; then i=$((i + 1)); nx=${s:i+1:1}; fi
    if [ "$nx" = '&' ]; then i=$((i + 1)); fd_copy && return; fi
    tgt=out
  }
  # $(...), `...`, <(...): the inner command is read as commands of its own. The word it sits in
  # (sha="$(...)") is kept, and goes on after it holding SUB.
  open_sub() {
    sq[depth]=$q; sw[depth]=$word; si[depth]=$inw; ss[depth]=$seg; sh[depth]=$has
    sf[depth]=$fl; so_[depth]=$so; sb_[depth]=$hsb; st[depth]=$tgt; sp[depth]=$par; sk[depth]=$1
    depth=$((depth + 1)); q=""; word=""; inw=0; seg=""; has=0; fl=""; so=""; hsb=""; tgt=""; par=0
  }
  close_sub() {
    endword; endseg
    depth=$((depth - 1))
    q=${sq[depth]}; seg=${ss[depth]}; has=${sh[depth]}; fl=${sf[depth]}; par=${sp[depth]}
    so=${so_[depth]}; hsb=${sb_[depth]}; tgt=${st[depth]}
    word="${sw[depth]}$SUB"; inw=1
  }
  read_heredocs() {  # i is at a newline: read each pending heredoc's body onto its command
    local k=0 line rest body
    while [ $k -lt $nhd ]; do
      body=""
      while [ $i -lt $n ]; do
        rest=${s:i+1}; line=${rest%%"$NL"*}
        i=$((i + 1 + ${#line}))
        [ "${hd_t[k]}" = 1 ] && line=${line#"${line%%[!$TAB]*}"}
        [ "$line" = "${hd_d[k]}" ] && break
        body+="$line$NL"
        if [ "${hd_q[k]}" = 0 ]; then case $line in *'$('*|*'`'*) ODD=1 ;; esac; fi
      done
      [ -n "${hd_s[k]}" ] && SEGH[hd_s[k]]="${SEGH[hd_s[k]]}$body"
      k=$((k + 1))
    done
    nhd=0
  }

  while [ $i -lt $n ]; do
    c=${s:i:1}
    if [ "$q" = "'" ]; then
      if [ "$c" = "'" ]; then q=""; else word+=$c; fi
      i=$((i + 1)); continue
    fi
    if [ "$c" = '\' ]; then
      local nx=${s:i+1:1}
      if [ "$q" = '"' ]; then
        case $nx in '"'|'\'|'$'|'`') word+=$nx ;; "$NL") ;; *) word+="\\$nx" ;; esac
      else
        [ "$nx" = "$NL" ] || word+=$nx
      fi
      inw=1; i=$((i + 2)); continue
    fi
    if [ "$c" = '$' ] && [ "${s:i+1:1}" = '(' ]; then open_sub '$'; i=$((i + 2)); continue; fi
    if [ "$c" = '`' ]; then
      if [ $depth -gt 0 ] && [ "${sk[depth-1]}" = '`' ]; then close_sub; else open_sub '`'; fi
      i=$((i + 1)); continue
    fi
    if [ "$q" = '"' ]; then
      if [ "$c" = '"' ]; then q=""; else word+=$c; fi
      i=$((i + 1)); continue
    fi
    case $c in
      "'"|'"') q=$c; inw=1 ;;
      ' '|"$TAB") endword ;;
      "$NL") endword; endseg; [ $nhd -gt 0 ] && read_heredocs ;;
      ';'|'|') endword; endseg ;;
      '&')
        if [ "${s:i+1:1}" = '>' ]; then endword; i=$((i + 1)); redir_out   # &> and &>>
        else endword; endseg; fi ;;
      '(') endword; endseg; par=$((par + 1)) ;;
      ')')
        if [ $par -gt 0 ]; then endword; endseg; par=$((par - 1))
        elif [ $depth -gt 0 ]; then close_sub
        else endword; endseg; fi ;;
      '#')
        if [ $inw = 0 ]; then
          while [ $i -lt $n ] && [ "${s:i:1}" != "$NL" ]; do i=$((i + 1)); done
          continue
        fi
        word+=$c ;;
      '>') fd_word; redir_out ;;
      '<')
        fd_word
        if [ "${s:i+1:1}" = '(' ]; then open_sub '<'; i=$((i + 2)); continue; fi
        if [ "${s:i+1:2}" = '<<' ]; then i=$((i + 2)); tgt=hs             # <<< here-string: text it is fed
        elif [ "${s:i+1:1}" = '&' ]; then i=$((i + 1)); fd_copy || tgt=in  # <&N, <&-
        elif [ "${s:i+1:1}" = '>' ]; then i=$((i + 1)); tgt=out            # <> opens a file for writing too
        elif [ "${s:i+1:1}" = '<' ]; then                                 # << heredoc: note its end word
          local strip=0 d="" dq=0 ch qq
          i=$((i + 2))
          [ "${s:i:1}" = '-' ] && { strip=1; i=$((i + 1)); }
          while [ "${s:i:1}" = ' ' ] || [ "${s:i:1}" = "$TAB" ]; do i=$((i + 1)); done
          while [ $i -lt $n ]; do
            ch=${s:i:1}
            case $ch in
              "'"|'"') dq=1; qq=$ch; i=$((i + 1))
                while [ $i -lt $n ] && [ "${s:i:1}" != "$qq" ]; do d+=${s:i:1}; i=$((i + 1)); done ;;
              '\') dq=1; i=$((i + 1)); d+=${s:i:1} ;;
              ' '|"$TAB"|"$NL"|';'|'&'|'|'|'<'|'>'|'('|')') break ;;
              *) d+=$ch ;;
            esac
            i=$((i + 1))
          done
          hd_d[nhd]=$d; hd_t[nhd]=$strip; hd_q[nhd]=$dq; hd_s[nhd]=""; nhd=$((nhd + 1))
          continue
        else tgt=in; fi ;;                                                # < file: read only
      *) word+=$c; inw=1 ;;
    esac
    i=$((i + 1))
  done
  [ -n "$q" ] || [ $depth -gt 0 ] && ODD=1
  while [ $depth -gt 0 ]; do close_sub; done
  endword; endseg
}

# Whole words, as regexes in variables (bash 3.2 reads them more reliably there).
RE_GIT='(^|[^a-z0-9_.-])git([^a-z0-9_.-]|$)'
RE_PUSH='(^|[^a-z0-9_-])push([^a-z0-9_-]|$)'
RE_GH='(^|[^a-z0-9_.-])gh([^a-z0-9_.-]|$)'
RE_DOTCLAUDE='(^|[^a-z0-9_.-])\.claude([^a-z0-9_-]|$)'
RE_CLAUDEMD='(^|[^a-z0-9_.-])claude\.md([^a-z0-9_-]|$)'
RE_SETTING='^(alias|remote|push|url|branch)\.'
RE_MERGE='^repos/([^/]+/[^/]+)/pulls/([0-9]+)/merge$'
RE_PRURL='^https://github\.com/([^/]+/[^/]+)/pull/([0-9]+)'
RE_SHA='^[0-9a-f]{40}$'
RE_MAIN='(^|[^a-z0-9_.-])main([^a-z0-9_.-]|$)'
# push, then main later in the same command (no ; & | or newline between)
RE_PUSH_MAIN='(^|[^a-z0-9_-])push([^a-z0-9_-][^;&|]*[^a-z0-9_.-]|[^a-z0-9_-])main([^a-z0-9_.-]|$)'

# text that pushes or reaches GitHub: "git ... push", gh, or GitHub's API address
risky() {
  local t; t=$(lower "$1")
  { [[ $t =~ $RE_GIT ]] && [[ $t =~ $RE_PUSH ]]; } || [[ $t =~ $RE_GH ]] || [[ $t == *api.github.com* ]]
}

# a push wrapped in something else, or written as code: final when main follows push in the same
# command, else a mistake
wrapped() {
  local t; t=$(lower "$1"); t=${t//"$NL"/;}
  [[ $t =~ $RE_GIT ]] && [[ $t =~ $RE_PUSH_MAIN ]] && decide deny "$MAINP"
  decide deny "$PLAIN"
}

# a path in .claude/ or CLAUDE.md, wherever it sits in the word (a path, an option, a line of code)
protected() {
  local t; t=$(lower "$1")
  [[ $t =~ $RE_DOTCLAUDE ]] || [[ $t =~ $RE_CLAUDEMD ]]
}

# commands that only read, so they may name a protected path (the files they write to are checked apart)
reads_only() {
  local j a args=0 script=0
  case $base in
    cat|head|tail|less|more|grep|egrep|fgrep|rg|ls|wc|diff|cmp|file|stat|du|tree|md5sum|sha256sum|shasum|readlink|realpath|basename|dirname|echo|printf|test|'['|jq|nl|cut|od) return 0 ;;
    find) for ((j = 1; j < nw; j++)); do case ${w[j]} in -delete|-exec*|-ok*|-fprint*|-fls) return 1 ;; esac; done; return 0 ;;
    sort)   # -o writes a file: no short cluster holding o, no long option starting --o
      for ((j = 1; j < nw; j++)); do case ${w[j]} in --o*) return 1 ;; --*) ;; -*o*) return 1 ;; esac; done
      return 0 ;;
    uniq|xxd)   # a second file named, or - as one, is a file they write; option values are skipped
      for ((j = 1; j < nw; j++)); do
        case ${w[j]} in
          -) return 1 ;;
          -f|-s|-w|-l|-c|-g) j=$((j + 1)) ;;
          -*) ;;
          *) args=$((args + 1)) ;;
        esac
      done
      [ $args -le 1 ]; return ;;
    sed)   # only -n -E -r -s and -e or --expression; no script (its w command writes) naming the rules
      for ((j = 1; j < nw; j++)); do
        a=${w[j]}
        case $a in
          -e|--expression) script=1; j=$((j + 1)); protected "${w[j]}" && return 1 ;;
          --expression=*) script=1; protected "${a#*=}" && return 1 ;;
          --*) return 1 ;;
          -*)
            if [[ $a =~ ^-[nErs]+$ ]]; then :
            elif [[ $a =~ ^-[nErs]*e$ ]]; then script=1; j=$((j + 1)); protected "${w[j]}" && return 1
            elif [[ $a =~ ^-[nErs]*e ]]; then script=1; protected "${a#*e}" && return 1   # -e'w ...'
            else return 1; fi ;;
          *) [ $script = 0 ] && { script=1; protected "$a" && return 1; } ;;
        esac
      done
      return 0 ;;
    git) case ${w[1]} in diff|log|show|status|blame|ls-files|ls-tree|cat-file|grep|shortlog) return 0 ;; esac ;;
  esac
  return 1
}

VERDICT=""   # what one command is: allow (a push or a GitHub read or a new pull request) or other

check_push() {
  local j a b pos=()
  # A push naming main in any form is final, whatever else is wrong with it.
  for ((j = 2; j < nw; j++)); do
    case "$(lower "${w[j]}")" in main|*/main|*:main|+main) decide deny "$MAINP" ;; esac
  done
  # A push setting in this clone could send even a well-formed push somewhere else.
  [ -z "$(git -C "$ROOT" config --get-all remote.origin.push 2>/dev/null)" ] \
    || decide deny "$FINAL this copy of the repo has a push setting (remote.origin.push) that could send a push somewhere else. $END"
  for ((j = 2; j < nw; j++)); do
    a=${w[j]}
    case $a in
      -u|--set-upstream) ;;
      -*) decide deny "$PUSH ('$a' is not allowed.)" ;;
      *) pos+=("$a") ;;
    esac
  done
  [ ${#pos[@]} = 2 ] || decide deny "$PUSH"
  [ "${pos[0]}" = origin ] || decide deny "$PUSH"
  b=${pos[1]}
  [[ $b =~ ^[A-Za-z0-9][A-Za-z0-9_./-]*$ ]] || decide deny "$PUSH"
  case "$(lower "$b")" in
    head|*_head|refs/*) decide deny "$PUSH ('$b' is not a branch name.)" ;;
  esac
  VERDICT=allow
}

check_git() {
  local j t
  VERDICT=other
  case ${w[1]} in
    push) check_push ;;
    send-pack|http-push) [[ $(lower "${w[*]}") =~ $RE_MAIN ]] && decide deny "$MAINP"; decide deny "$PUSH" ;;
    config)
      for ((j = 2; j < nw; j++)); do
        t=$(lower "${w[j]}")
        [[ $t =~ $RE_SETTING ]] \
          && decide deny "$FINAL this git setting could change where a push goes. $END"
      done ;;
    -*)   # options before the subcommand (-C, -c, --git-dir): no push or alias through them
      for ((j = 1; j < nw; j++)); do
        t=$(lower "${w[j]}")
        case $t in *push*|*alias*) wrapped "${w[*]}" ;; esac
      done ;;
  esac
}

check_gh_api() {
  local j a v method="" field=0 ep="" lm sha=""
  for ((j = 2; j < nw; j++)); do
    a=${w[j]}; v=""
    case $a in
      -X|--method) j=$((j + 1)); method=${w[j]} ;;
      --method=*) method=${a#*=} ;;
      -X*) method=${a#-X} ;;
      -f|-F|--field|--raw-field) field=1; j=$((j + 1)); v=${w[j]} ;;
      --field=*|--raw-field=*) field=1; v=${a#*=} ;;
      -f*|-F*) field=1; v=${a#-?} ;;
      --input|--input=*) field=1; [ "$a" = --input ] && j=$((j + 1)) ;;
      -H|--header|-q|--jq|-t|--template|--cache|--hostname|-p|--preview) j=$((j + 1)) ;;
      -*) ;;
      *) if [ -z "$ep" ]; then ep=$a; else decide deny "$GHW"; fi ;;
    esac
    case $v in sha=*) sha=${v#sha=} ;; esac
  done
  method=$(printf '%s' "$method" | tr 'a-z' 'A-Z')
  [ -n "$method" ] || { [ $field = 1 ] && method=POST || method=GET; }
  ep=${ep#https://api.github.com}; ep=${ep#/}; ep=${ep%%\?*}
  lm=$(lower "$ep")
  [ "$lm" = graphql ] && decide deny "$GHW"
  case $method in
    GET|HEAD) VERDICT=allow; return ;;
    POST) [[ $ep =~ ^repos/[^/]+/[^/]+/pulls$ ]] && { VERDICT=allow; return; } ;;
    PUT)
      if [[ $ep =~ $RE_MERGE ]]; then
        add_merge "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "$sha"; VERDICT=merge; return
      fi ;;
  esac
  decide deny "$GHW"
}

check_gh_pr_merge() {
  local j a pr="" repo="" sha=""
  for ((j = 3; j < nw; j++)); do
    a=${w[j]}
    case $a in
      -R|--repo) j=$((j + 1)); repo=${w[j]} ;;
      --repo=*) repo=${a#*=} ;;
      --match-head-commit) j=$((j + 1)); sha=${w[j]} ;;
      --match-head-commit=*) sha=${a#*=} ;;
      -b|--body|-F|--body-file|-t|--subject|-A|--author-email) j=$((j + 1)) ;;
      -*) ;;
      *) [ -z "$pr" ] && pr=$a ;;
    esac
  done
  if [[ $pr =~ $RE_PRURL ]]; then
    [ -n "$repo" ] || repo=${BASH_REMATCH[1]}
    pr=${BASH_REMATCH[2]}
  fi
  add_merge "$repo" "$pr" "$sha"
  VERDICT=merge
}

check_gh() {
  VERDICT=other
  case ${w[1]} in
    api) check_gh_api ;;
    pr)
      case ${w[2]} in
        create|view|list|diff|checks|status) VERDICT=allow ;;
        merge) check_gh_pr_merge ;;
        *) decide deny "$GHW" ;;
      esac ;;
    search|status|help|--help|--version) VERDICT=allow ;;
    *)
      case ${w[2]} in
        view|list|status|diff|checks) VERDICT=allow ;;
        *) decide deny "$GHW" ;;
      esac ;;
  esac
}

text_arg() {  # is word j a message or a field value, which is text, not a path? (git commit -m, gh api -f)
  local a=${w[j-1]} b=${w[j]}
  case "$base ${w[1]}" in
    "git commit")
      [[ $a =~ ^-[a-zA-Z]*m$ ]] || [ "$a" = --message ] || [[ $b == -m?* ]] || [[ $b == --message=* ]] ;;
    "gh api")
      case $a in -f|-F|--field|--raw-field) return 0 ;; esac
      case $b in -f?*|-F?*|--field=*|--raw-field=*) return 0 ;; esac
      return 1 ;;
    "gh pr")
      [ "${w[2]}" = create ] && case $a in -t|--title|-b|--body) true ;; *) false ;; esac ;;
    *) return 1 ;;
  esac
}

check_command() {  # one simple command, in w (nw words), with its flag in fl, files written in o, heredocs in hb
  local j b
  base=${w[0]##*/}
  for ((j = 0; j < nw; j++)); do
    [ $j -gt 0 ] && text_arg && continue
    protected "${w[j]}" && { reads_only || decide deny "$OWN"; break; }
  done
  for b in "${o[@]}"; do protected "$b" && decide deny "$OWN"; done
  # text fed to a shell or an interpreter (heredoc, here-string) is code: it may not push, reach
  # GitHub or touch the rules
  if [ -n "$hb" ] && interp "$base"; then
    protected "$hb" && decide deny "$OWN"
    risky "$hb" && wrapped "$hb"
  fi
  case $base in
    git) check_git ;;
    gh) check_gh ;;
    bash|sh|zsh|dash|ksh)   # read the command given with -c as commands of its own
      VERDICT=other
      for ((j = 1; j < nw; j++)); do
        if [[ ${w[j]} =~ ^-[a-z]*c[a-z]*$ ]]; then tokenize "${w[j+1]}"; break; fi
      done
      [ $ODD = 1 ] && risky "$cmd" && wrapped "$cmd"
      check_fed_code ;;
    eval)
      VERDICT=other; tokenize "${w[*]:1}"
      [ $ODD = 1 ] && risky "$cmd" && wrapped "$cmd"
      check_fed_code ;;
    *)
      VERDICT=other
      local g=0 p=0
      for ((j = 0; j < nw; j++)); do
        b=${w[j]##*/}
        [ "$b" = git ] && g=1
        [ "$b" = push ] && p=1
        [ "$b" = gh ] && decide deny "$PLAIN"
        [ $j -gt 0 ] && risky "${w[j]}" && wrapped "${w[j]}"
      done
      [ $g = 1 ] && [ $p = 1 ] && wrapped "${w[*]}" ;;
  esac
}

interp() {  # is $1 a shell or an interpreter that runs the text it is fed?
  case $1 in bash|sh|zsh|dash|ksh|source|.|python*|node|perl|ruby|php|deno|bun|osascript) return 0 ;; esac
  return 1
}

# An interpreter in the line reads its input as code (cat <<'EOF' | bash, env bash <<EOF): then
# every heredoc and here-string in the line is checked as code. An interpreter is any word of a
# command (so env, timeout, nohup, sudo or exec before it count); it is given code inline, and
# reads its input as data, only with -c for a shell (-e there is "stop on error") or -c or -e for
# the others. Run after every reading of the line, nested ones (bash -c, eval) included.
check_fed_code() {
  local k j i b inline fed=0
  for ((k = 0; k < ${#SEGS[@]} && fed == 0; k++)); do
    split "${SEGS[k]}"
    for ((i = 0; i < ${#parts[@]}; i++)); do
      b=${parts[i]##*/}
      interp "$b" || continue
      inline=0
      for ((j = i + 1; j < ${#parts[@]}; j++)); do
        case $b in
          bash|sh|zsh|dash|ksh) [[ ${parts[j]} =~ ^-[a-zA-Z]*c[a-zA-Z]*$ ]] && inline=1 ;;
          *) [[ ${parts[j]} =~ ^-[a-zA-Z]*[ce][a-zA-Z]*$ ]] && inline=1 ;;
        esac
      done
      [ $inline = 0 ] && { fed=1; break; }
    done
  done
  [ $fed = 1 ] || return 0
  for ((k = 0; k < ${#SEGS[@]}; k++)); do
    [ -n "${SEGH[k]}" ] || continue
    protected "${SEGH[k]}" && decide deny "$OWN"
    risky "${SEGH[k]}" && wrapped "${SEGH[k]}"
  done
}

split() {  # split <US-joined text>: the words, into the array named parts
  local rest=$1
  parts=()
  while [[ $rest == *"$US"* ]]; do parts+=("${rest%%"$US"*}"); rest=${rest#*"$US"}; done
  parts+=("$rest")
}

check_shell() {  # $1 = the command
  local cmd=$1 k all=1 w nw fl o hb base parts
  tokenize "$cmd"
  [ $ODD = 1 ] && risky "$cmd" && wrapped "$cmd"
  check_fed_code
  k=0
  while [ $k -lt ${#SEGS[@]} ]; do   # tokenize may add commands (bash -c, eval) as this runs
    split "${SEGS[k]}"; w=("${parts[@]}"); nw=${#w[@]}
    o=(); [ -n "${SEGO[k]}" ] && { split "${SEGO[k]}"; o=("${parts[@]}"); }
    fl=${SEGF[k]}; hb=${SEGH[k]}
    check_command
    # never an allow for a command that writes to a file: that is left to Claude Code
    [ "$VERDICT" = allow ] && [ "$fl" != r ] || all=0
    k=$((k + 1))
  done
  [ ${#MERGES[@]} -gt 0 ] && ask_merge
  [ $all = 1 ] && [ ${#SEGS[@]} -gt 0 ] && decide allow "A branch push, a GitHub read or a new pull request."
  exit 0   # anything else is left to Claude Code
}

# .claude/ or CLAUDE.md differs from the last commit (a tracked or staged file, changed, staged
# or not) and also from origin/main, so taking Miguel's newer rules from main locks nothing.
# With no origin/main to compare, it counts as different.
rules_changed() {
  [ -n "$(git -C "$ROOT" status --porcelain --untracked-files=no -- .claude CLAUDE.md 2>/dev/null)" ] \
    && ! git -C "$ROOT" diff --quiet refs/remotes/origin/main -- .claude CLAUDE.md 2>/dev/null
}

case $tool in
  Bash)
    c=$(jq -r '.tool_input.command // ""' <<<"$input")
    t=${c#"${c%%[![:space:]]*}"}; t=${t%"${t##*[![:space:]]}"}
    [ "$t" = "$UNDO_CMD" ] && decide allow "Puts .claude/ and CLAUDE.md back as last committed, staged changes included."
    rules_changed && decide deny "$DIRTY"
    check_shell "$c" ;;
  mcp__*__*)
    rules_changed && decide deny "$DIRTY"
    check_connector ;;
esac
exit 0
