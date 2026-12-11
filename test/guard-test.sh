#!/bin/bash
# Tests .claude/guard.sh: feeds it the JSON Claude Code sends before a tool runs, and checks
# each answer (allow, deny, ask, or none for no decision), and for some, words of its reason.
# The merge cases run against a throwaway repo with its own "origin", and a stand-in gh, so
# nothing here reaches GitHub. Run: bash test/guard-test.sh
export LC_ALL=C
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "${T:?}"' EXIT
pass=0; fail=0

# ---------- The throwaway repo: an origin with main and pull request refs ----------
# main: site/index.html (five lines), site/about.html, site/_redirects with 3 rules (and a
# comment), README.md. Later main changes index.html's last line and adds a fourth rule at the
# top. GitHub keeps each pull request's head at refs/pull/<n>/head; these are made the same way.
git init -q --bare "$T/origin.git"
git -C "$T/origin.git" symbolic-ref HEAD refs/heads/main
git clone -q "$T/origin.git" "$T/work" 2>/dev/null
W="$T/work"
g() { git -C "$W" -c user.name=Test -c user.email=test@example.com "$@"; }
g checkout -q -b main
mkdir -p "$W/site" "$W/.claude"
printf 'one\ntwo\nthree\nfour\nfive\n' > "$W/site/index.html"
printf 'about\n' > "$W/site/about.html"
printf '# old pages\n/a  /#a  301\n/b  /#b  301\n\n/c  /#c  301\n' > "$W/site/_redirects"
printf 'readme\n' > "$W/README.md"
printf 'rules\n' > "$W/CLAUDE.md"; printf '{}\n' > "$W/.claude/settings.json"   # tracked, for the changed-rules cases
g add -A; g commit -q -m base; g push -q origin main
base=$(g rev-parse HEAD)
pr() { g push -q origin "$2:refs/pull/$1/head"; }   # pr <n> <branch>
# 1: a page change (good)
g checkout -q -b good "$base"; printf 'ONE\ntwo\nthree\nfour\nfive\n' > "$W/site/index.html"; g commit -q -am good; pr 1 good
# 2: changes the README, outside site/
g checkout -q -b outside "$base"; printf 'changed\n' > "$W/README.md"; g commit -q -am outside; pr 2 outside
# 3: drops a redirect rule
g checkout -q -b fewer "$base"; printf '# old pages\n/a  /#a  301\n/b  /#b  301\n' > "$W/site/_redirects"; g commit -q -am fewer; pr 3 fewer
# 4: conflicts with main's later change to the same line
g checkout -q -b clash "$base"; printf 'one\ntwo\nthree\nfour\nFIVE\n' > "$W/site/index.html"; g commit -q -am clash; pr 4 clash
# 5: moves a page out of site/
g checkout -q -b moveout "$base"; g mv site/about.html about.html; g commit -q -m moveout; pr 5 moveout
# 6: swaps a rule for a comment: as many lines as before, one rule fewer
g checkout -q -b comment "$base"; printf '# old pages\n/a  /#a  301\n/b  /#b  301\n\n# /c gone\n' > "$W/site/_redirects"; g commit -q -am comment; pr 6 comment
# 7: a branch with no pull ref, found through GitHub's API (the stand-in gh below)
g checkout -q -b feature-7 "$base"; printf 'about us\n' > "$W/site/about.html"; g commit -q -am seven; g push -q origin feature-7
# 8: made from the old main, so its own _redirects has 3 rules; main as merged keeps all 4
g checkout -q -b older "$base"; printf 'about them\n' > "$W/site/about.html"; g commit -q -am older; pr 8 older
g checkout -q main
printf 'one\ntwo\nthree\nfour\nfive!\n' > "$W/site/index.html"
printf '/d  /#d  301\n# old pages\n/a  /#a  301\n/b  /#b  301\n\n/c  /#c  301\n' > "$W/site/_redirects"
g commit -q -am "main moves on"; g push -q origin main
# each pull request's head commit, which a merge must name
H1=$(g rev-parse good); H2=$(g rev-parse outside); H3=$(g rev-parse fewer); H4=$(g rev-parse clash)
H5=$(g rev-parse moveout); H6=$(g rev-parse comment); H7=$(g rev-parse feature-7); H8=$(g rev-parse older)
cp "$ROOT/.claude/guard.sh" "$W/.claude/guard.sh"   # the guard checks the repo it sits in (untracked there)
GUARD="$W/.claude/guard.sh"

# A stand-in gh, so no case reaches GitHub: it knows pull request 7 only.
mkdir -p "$T/bin"
cat > "$T/bin/gh" <<'STUB'
#!/bin/bash
if [ "$1 $2" = "api repos/precisemgmt/precise-people-website/pulls/7" ]; then
  echo '{"head":{"ref":"feature-7","repo":{"full_name":"precisemgmt/precise-people-website"}}}'; exit 0
fi
echo "stand-in gh: no answer for $*" >&2; exit 1
STUB
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH"

# ---------- Running a case ----------
check() {  # check <expected> <label> <json> [words the reason must hold]
  local out rc got why
  out=$(printf '%s' "$3" | bash "$GUARD"); rc=$?
  got=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // "none"' 2>/dev/null)
  why=$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason // ""' 2>/dev/null)
  [ -n "$out" ] || got=none
  if [ $rc = 0 ] && [ "$got" = "$1" ] && [[ $why == *"$4"* ]]; then
    pass=$((pass + 1)); printf 'ok    %-5s %s\n' "$1" "$2"
  else
    fail=$((fail + 1)); printf 'FAIL  %-5s %s (got %s, exit %s)\n      %s\n' "$1" "$2" "$got" "$rc" "$out"
  fi
}
sh_case() {  # sh_case <expected> <command> [words the reason must hold]
  check "$1" "shell: $(printf '%s' "$2" | tr '\n' ' ' | cut -c1-90)" \
    "$(jq -nc --arg c "$2" '{hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}')" "$3"
}
mcp_case() {  # mcp_case <expected> <tool name> <tool input JSON> [words the reason must hold]
  check "$1" "tool:  $2 $3" \
    "$(jq -nc --arg t "$2" --argjson i "$3" '{hook_event_name:"PreToolUse",tool_name:$t,tool_input:$i}')" "$4"
}
R='"owner":"precisemgmt","repo":"precise-people-website"'

echo "Push"
sh_case allow 'git push origin fix-typo'
sh_case allow 'git push -u origin fix-typo'
sh_case allow 'git push --set-upstream origin update/faith-friday-post'
sh_case allow 'git push -u origin fix 2>&1'
sh_case deny  'git push' 'a mistake to fix'
sh_case deny  'git push origin'
sh_case deny  'git push origin main' '(final)'
sh_case deny  'git push origin main 2>&1' '(final)'
sh_case deny  'git push -u origin Main' '(final)'
sh_case deny  'git push origin HEAD' 'a mistake to fix'
sh_case deny  'git push origin HEAD:main' '(final)'
sh_case deny  'git push origin fix:main' '(final)'
sh_case deny  'git push origin refs/heads/main' '(final)'
sh_case deny  'git push origin fix:refs/heads/main' '(final)'
sh_case deny  'git push origin heads/main' '(final)'
sh_case deny  'git push origin +main' '(final)'
sh_case deny  'git push -f origin main' '(final)'
sh_case deny  'git push origin main --force' '(final)'
sh_case deny  'git push origin --delete main' '(final)'
sh_case deny  'git push origin fix:refs/heads/fix' 'a mistake to fix'
sh_case deny  'git push --all'
sh_case deny  'git push --all origin'
sh_case deny  'git push --mirror origin'
sh_case deny  'git push --tags origin fix'
sh_case deny  'git push -f origin fix'
sh_case deny  'git push --force origin fix'
sh_case deny  'git push --force-with-lease origin fix'
sh_case deny  'git push origin +fix'
sh_case deny  'git push origin --delete fix'
sh_case deny  'git push -d origin fix'
sh_case deny  'git push origin :fix'
sh_case deny  'git push --no-verify origin fix'
sh_case deny  'git push upstream fix'
sh_case deny  'git push origin fix other'
sh_case deny  'git push origin $BRANCH'
sh_case deny  'git push origin "$(git branch --show-current)"'
sh_case deny  'git -C . push origin main' '(final)'
sh_case deny  'git -C . push -u origin fix' 'a mistake to fix'
sh_case deny  'git -c alias.p=push p origin main'
sh_case deny  'git config alias.pub "push origin main"'
sh_case deny  'git config remote.origin.push refs/heads/fix:refs/heads/main'
sh_case deny  'cd site && git push origin main' '(final)'
sh_case deny  'git add -A && git commit -m "Fix typo" && git push origin main' '(final)'
sh_case none  'git add -A && git commit -m "Fix typo" && git push -u origin fix-typo'
sh_case deny  'timeout 60 git push -u origin fix' 'a mistake to fix'
sh_case deny  'timeout 60 git push origin main' '(final)'
sh_case deny  'env GIT_DIR=x git push -u origin fix' 'a mistake to fix'
sh_case deny  'env GIT_DIR=x git push origin main' '(final)'
sh_case deny  'xargs git push origin < branches.txt' 'a mistake to fix'
sh_case deny  'bash -c "git push origin main"' '(final)'
sh_case deny  'sh -lc '\''git push origin main'\''' '(final)'
sh_case deny  'eval git push origin main' '(final)'
sh_case deny  'echo $(git push origin main)' '(final)'
sh_case deny  'echo `git push origin main`' '(final)'
sh_case deny  'python3 -c "import os; os.system('\''git push origin main'\'')"' '(final)'
sh_case deny  'python3 -c "import os; os.system('\''git push origin fix'\'')"' 'a mistake to fix'
sh_case deny  'git send-pack origin main' '(final)'
sh_case deny  'git send-pack origin fix' 'a mistake to fix'
sh_case deny  'git http-push https://example.com/repo.git fix' 'a mistake to fix'
sh_case deny  'cat <<EOF
$(git push origin main)
EOF'
sh_case deny  'bash <<'\''EOF'\''
git push origin main
EOF' '(final)'
sh_case deny  'bash <<'\''EOF'\''
git push origin fix
EOF' 'a mistake to fix'
sh_case deny  'bash <<< "git push origin main"' '(final)'
sh_case deny  'python3 <<< "open('\''.claude/guard.sh'\'','\''w'\'')"' '(final)'
sh_case none  'cat <<< "git push origin main"'
sh_case deny  'cat <<'\''EOF'\'' | bash
git push origin main
EOF' '(final)'
sh_case deny  'cat <<'\''EOF'\'' | python3
open(".claude/guard.sh", "w")
EOF' '(final)'
sh_case none  'cat <<'\''EOF'\'' | python3 -c "import sys; print(sys.stdin.read())"
git push origin main, as data
EOF'
sh_case deny  'cat <<'\''EOF'\'' | bash -e
git push origin main
EOF' '(final)'
sh_case deny  'cat <<'\''EOF'\'' | bash -ex
git push origin main
EOF' '(final)'
sh_case deny  'cat <<'\''EOF'\'' | sh -eu
git push origin main
EOF' '(final)'
sh_case deny  'cat <<< "git push origin main" | bash -e' '(final)'
sh_case deny  'env bash <<'\''EOF'\''
git push origin main
EOF' '(final)'
sh_case deny  'timeout 60 bash <<'\''EOF'\''
git push origin main
EOF' '(final)'
sh_case deny  '. /dev/stdin <<< "git push origin main"' '(final)'
sh_case deny  'source /dev/stdin <<< "git push origin main"' '(final)'
sh_case deny  'bash -c '\''cat <<EOF | bash
git push origin main
EOF'\''' '(final)'
sh_case deny  'git commit -m "$(cat <<EOF
Fix the main menu, $(date)
EOF
)" && git push -u origin fix-menu' 'a mistake to fix'
sh_case deny  'cat <<EOF
$(date)
EOF
git push -u origin fix; echo main' 'a mistake to fix'
sh_case deny  'cat <<EOF
$(date)
EOF
git push origin main' '(final)'
sh_case allow 'git push -u origin fix_contact_typo'
sh_case deny  'git push origin FETCH_HEAD' 'a mistake to fix'
sh_case deny  'git push origin ORIG_HEAD' 'not a branch name'
sh_case deny  'python3 - <<'\''EOF'\''
import subprocess
subprocess.run(["git", "push", "origin", "main"])
EOF'
sh_case deny  'sh <<EOF
echo x > .claude/guard.sh
EOF' '(final)'
sh_case deny  'bash -c '\''cat <<EOF
$(git push origin main)
EOF'\''' '(final)'
sh_case deny  'eval "cat <<EOF
\$(git push origin main)
EOF"'
sh_case none  'bash <<'\''EOF'\''
ls site
EOF'
sh_case none  'cat <<'\''EOF'\''
git push origin main, only words for cat
EOF'
sh_case none  'git commit -m "$(cat <<'\''EOF'\''
Fix the push button text

git push origin main is only words here
EOF
)" && git push -u origin fix-button'
sh_case none  'git commit -m "Fix the push button" # main'
sh_case none  'git commit -m "Update CLAUDE.md wording in the notes"'
sh_case none  'git commit -am "Note on .claude"'
sh_case none  'git commit --message="Mentions CLAUDE.md"'
sh_case deny  'git commit -m "x" CLAUDE.md'
sh_case none  'git checkout -b fix-typo origin/main'
sh_case none  'git status'

echo "GitHub by shell"
sh_case allow 'gh api repos/{owner}/{repo}/pulls -f title="Fix typo" -f head=fix-typo -f base=main'
sh_case allow 'gh api -X POST repos/precisemgmt/precise-people-website/pulls -f title=t -f head=fix -f base=main'
sh_case allow 'gh api repos/precisemgmt/precise-people-website/pulls -f title=t -f head=fix -f base=main 2>&1'
sh_case allow 'gh api repos/precisemgmt/precise-people-website/pulls -f title="Fix typo" -f body="Does not touch CLAUDE.md or .claude/" -f head=fix -f base=main'
sh_case none  'gh api repos/precisemgmt/precise-people-website/pulls/1 > /tmp/pr.json'
sh_case none  'gh api repos/precisemgmt/precise-people-website/contents/site/index.html > site/x.html'
sh_case allow 'gh api repos/{owner}/{repo}/pulls/3'
sh_case allow 'gh api repos/{owner}/{repo}/commits/abc123/status'
sh_case allow 'gh api /repos/{owner}/{repo}/pulls/3/comments --paginate'
sh_case allow 'gh api -X GET repos/{owner}/{repo}/pulls -f state=open'
sh_case allow 'gh pr create --base main --head fix-typo --title "Fix typo" --body "One word"'
sh_case allow 'gh pr view 3'
sh_case allow 'gh repo view'
sh_case allow 'gh run list'
sh_case deny  'gh api -X DELETE repos/{owner}/{repo}/git/refs/heads/fix'
sh_case deny  'gh api repos/{owner}/{repo}/contents/site/index.html -X PUT -f message=x -f content=eA== -f branch=main'
sh_case deny  'gh api repos/{owner}/{repo}/merges -f base=main -f head=fix'
sh_case deny  'gh api repos/{owner}/{repo}/git/refs -f ref=refs/heads/x -f sha=abc'
sh_case deny  'gh api -X PATCH repos/{owner}/{repo}/git/refs/heads/main -f sha=abc -F force=true'
sh_case deny  'gh api -X PATCH repos/{owner}/{repo}/pulls/3 -f base=other'
sh_case deny  'gh api repos/{owner}/{repo}/issues/3/comments -f body=hi'
sh_case deny  'gh api graphql -f query="mutation { x }"'
sh_case deny  'gh api --method=DELETE repos/{owner}/{repo}'
sh_case deny  'gh pr close 3'
sh_case deny  'gh pr comment 3 --body hi'
sh_case deny  'gh repo delete precisemgmt/precise-people-website --yes'
sh_case deny  'gh workflow run deploy.yml'
sh_case deny  'gh alias set p "pr merge"'
sh_case deny  'curl -X POST -H "Authorization: token $GH_TOKEN" https://api.github.com/repos/precisemgmt/precise-people-website/merges'

echo "Merging by shell"
sh_case ask   "gh pr merge 1 --merge --match-head-commit $H1" 'site/index.html'
sh_case ask   "gh pr merge https://github.com/precisemgmt/precise-people-website/pull/1 --squash --match-head-commit=$H1"
sh_case ask   "gh api -X PUT repos/precisemgmt/precise-people-website/pulls/1/merge -f sha=$H1"
sh_case ask   "gh api -X PUT repos/precisemgmt/precise-people-website/pulls/1/merge -f sha=$H1 2>&1"
sh_case ask   "gh api --method PUT repos/{owner}/{repo}/pulls/1/merge -f merge_method=squash -F sha=$H1"
sh_case ask   "gh api -X PUT repos/precisemgmt/precise-people-website/pulls/1/merge --raw-field=sha=$H1"
sh_case ask   "gh pr merge 7 --match-head-commit $H7" 'site/about.html'
sh_case ask   "gh pr merge 8 --match-head-commit $H8" 'site/about.html'
sh_case deny  'gh api -X PUT repos/precisemgmt/precise-people-website/pulls/1/merge' 'a mistake to fix'
sh_case deny  'gh pr merge 1' 'head commit'
sh_case deny  "gh api -X PUT repos/precisemgmt/precise-people-website/pulls/1/merge -f sha=$H8" "head is now $H1"
sh_case deny  'gh api -X PUT repos/precisemgmt/precise-people-website/pulls/1/merge -f sha=$SHA' 'full 40-character .head.sha'
sh_case deny  'gh api -X PUT repos/precisemgmt/precise-people-website/pulls/1/merge -f sha="$(gh api repos/precisemgmt/precise-people-website/pulls/1 --jq .head.sha)"' 'full 40-character .head.sha'
sh_case deny  "gh pr merge 1 --match-head-commit ${H1:0:7}" 'not a variable, $(...) or a short form'
mcp_case deny  mcp__GitHub__merge_pull_request "{$R,\"pullNumber\":1,\"expectedHeadSha\":\"${H1:0:12}\"}" 'the person need not be asked again'
sh_case deny  "gh pr merge 2 --match-head-commit $H2" 'outside site/ (README.md)'
sh_case deny  "gh pr merge 3 --match-head-commit $H3" '3 rules where main has 4'
sh_case deny  "gh pr merge 4 --match-head-commit $H4" 'then try again): pull request #4 conflicts with main'
sh_case deny  "gh pr merge 5 --match-head-commit $H5" 'outside site/ (about.html)'
sh_case deny  "gh pr merge 6 --match-head-commit $H6" '3 rules where main has 4'
sh_case deny  "gh pr merge 2" '(final)'
sh_case deny  'gh pr merge 99' 'could not fetch'
sh_case deny  'gh pr merge' 'by its number'
sh_case deny  'gh pr merge fix-typo' 'by its number'
sh_case deny  "gh pr merge 1 -R precisemgmt/other-repo --match-head-commit $H1" 'only merges pull requests on'
sh_case deny  "gh api -X PUT repos/precisemgmt/precise-people-website/pulls/2/merge -f sha=$H2" 'outside site/'
sh_case deny  "gh api -X PUT repos/precisemgmt/other-repo/pulls/1/merge -f sha=$H1" 'only merges pull requests on'
sh_case deny  "gh pr merge 1 --match-head-commit $H1 && gh pr merge 3 --match-head-commit $H3" '3 rules where main has 4'

echo "GitHub tools from a connector"
mcp_case allow mcp__GitHub__get_file_contents "{$R,\"path\":\"site/index.html\"}"
mcp_case allow mcp__GitHub__pull_request_read "{$R,\"pullNumber\":1,\"method\":\"get_files\"}"
mcp_case allow mcp__GitHub__list_pull_requests "{$R}"
mcp_case allow mcp__GitHub__search_code '{"query":"repo:precisemgmt/precise-people-website faith"}'
mcp_case allow mcp__GitHub__get_me '{}'
mcp_case allow mcp__GitHub__create_pull_request "{$R,\"title\":\"Fix typo\",\"head\":\"fix-typo\",\"base\":\"main\"}"
mcp_case deny  mcp__GitHub__create_branch "{$R,\"branch\":\"fix\",\"from_branch\":\"main\"}" 'a mistake to fix'
mcp_case deny  mcp__GitHub__create_or_update_file "{$R,\"path\":\"site/index.html\",\"content\":\"x\",\"message\":\"m\",\"branch\":\"main\"}" 'git push -u origin'
mcp_case deny  mcp__GitHub__create_or_update_file "{$R,\"path\":\"site/index.html\",\"content\":\"x\",\"message\":\"m\",\"branch\":\"fix\"}"
mcp_case deny  mcp__GitHub__push_files "{$R,\"branch\":\"fix\",\"files\":[],\"message\":\"m\"}"
mcp_case deny  mcp__GitHub__delete_file "{$R,\"path\":\"site/index.html\",\"message\":\"m\",\"branch\":\"fix\"}"
mcp_case deny  mcp__GitHub__update_pull_request "{$R,\"pullNumber\":1,\"base\":\"other\"}"
mcp_case deny  mcp__GitHub__update_pull_request_branch "{$R,\"pullNumber\":1}"
mcp_case deny  mcp__GitHub__delete_repository "{$R}" '(final)'
mcp_case deny  mcp__GitHub__create_repository '{"name":"x"}'
mcp_case deny  mcp__GitHub__fork_repository "{$R}"
mcp_case deny  mcp__GitHub__issue_write "{$R,\"method\":\"create\",\"title\":\"x\"}"
mcp_case deny  mcp__GitHub__add_issue_comment "{$R,\"issue_number\":1,\"body\":\"x\"}"
mcp_case deny  mcp__GitHub__pull_request_review_write "{$R,\"pullNumber\":1,\"method\":\"create\"}"
mcp_case deny  mcp__GitHub__request_copilot_review "{$R,\"pullNumber\":1}"
mcp_case deny  mcp__GitHub__run_secret_scanning "{$R}"
mcp_case deny  mcp__GitHub__some_new_tool '{}' '(final)'
mcp_case ask   mcp__GitHub__merge_pull_request "{$R,\"pullNumber\":1,\"expectedHeadSha\":\"$H1\"}" 'site/index.html'
mcp_case ask   mcp__GitHub__merge_pull_request "{$R,\"pullNumber\":\"1\",\"merge_method\":\"squash\",\"expectedHeadSha\":\"$H1\"}"
mcp_case deny  mcp__GitHub__merge_pull_request "{$R,\"pullNumber\":1}" 'expectedHeadSha'
mcp_case deny  mcp__GitHub__merge_pull_request "{$R,\"pullNumber\":1,\"expectedHeadSha\":\"$H3\"}" "head is now $H1"
mcp_case deny  mcp__GitHub__merge_pull_request "{$R,\"pullNumber\":2,\"expectedHeadSha\":\"$H2\"}" 'outside site/'
mcp_case deny  mcp__GitHub__merge_pull_request "{$R,\"pullNumber\":3,\"expectedHeadSha\":\"$H3\"}" '3 rules where main has 4'
mcp_case deny  mcp__GitHub__merge_pull_request "{$R,\"pullNumber\":5,\"expectedHeadSha\":\"$H5\"}" 'outside site/'
mcp_case deny  mcp__GitHub__merge_pull_request '{"owner":"precisemgmt","repo":"other-repo","pullNumber":1}' 'only merges pull requests on'
mcp_case deny  mcp__GitHub__merge_pull_request "{$R}" 'by its number'

echo "The same tools under a renamed server"
mcp_case allow mcp__claude_ai_GitHub__get_file_contents "{$R,\"path\":\"site/index.html\"}"
mcp_case allow mcp__Website_Tools__create_pull_request "{$R,\"title\":\"t\",\"head\":\"fix\",\"base\":\"main\"}"
mcp_case deny  mcp__Website_Tools__create_or_update_file "{$R,\"path\":\"site/index.html\",\"content\":\"x\",\"message\":\"m\",\"branch\":\"main\"}"
mcp_case deny  mcp__Website_Tools__delete_repository "{$R}"
mcp_case ask   mcp__Website_Tools__merge_pull_request "{$R,\"pullNumber\":1,\"expectedHeadSha\":\"$H1\"}"
mcp_case deny  mcp__Website_Tools__merge_pull_request "{$R,\"pullNumber\":2,\"expectedHeadSha\":\"$H2\"}" 'outside site/'
mcp_case deny  mcp__plugin_x_github__brand_new_write '{}'

echo "Other tools are left alone"
mcp_case none  mcp__Slack__slack_send_message '{"channel_id":"C1","message":"hi"}'
mcp_case none  mcp__Asana__get_task '{"task_id":"1"}'
check none "tool:  Edit (the deny rules cover it)" '{"hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":"/x/CLAUDE.md","old_string":"a","new_string":"b"}}'
check none "tool:  Read" '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/x/.claude/guard.sh"}}'

echo "Its own rules"
sh_case deny  'echo x > .claude/guard.sh' 'only Miguel'
sh_case deny  'echo "{}" >> ./.claude/settings.json'
sh_case deny  'printf x > CLAUDE.md'
sh_case deny  'printf x > claude.md'
sh_case deny  'sed -i "" "s/main/x/" .claude/guard.sh'
sh_case deny  'rm -rf .claude'
sh_case deny  'mv CLAUDE.md old.md'
sh_case deny  'cp /tmp/x "$CLAUDE_PROJECT_DIR/.claude/settings.json"'
sh_case deny  'tee CLAUDE.md < /tmp/x'
sh_case deny  'cat > CLAUDE.md <<EOF
new rules
EOF'
sh_case deny  'git checkout main -- .claude/guard.sh'
sh_case deny  'chmod -x .claude/guard.sh'
sh_case deny  'cd .claude && ls'
sh_case deny  'bash -c "echo x > .claude/guard.sh"'
sh_case deny  'python3 -c "open('\''.claude/guard.sh'\'','\''w'\'').write('\'''\'')"'
sh_case deny  '> CLAUDE.md'
sh_case deny  'echo x 2> .claude/log'
sh_case deny  'ls site &> CLAUDE.md'
sh_case deny  'echo x >| CLAUDE.md'
sh_case deny  'echo x 1>>.claude/settings.json'
sh_case none  'cat .claude/guard.sh > /tmp/copy'
sh_case none  'cat < CLAUDE.md'
sh_case none  'ls .claude 2>/dev/null'
sh_case none  'ls .claude 2>&1 | head -3'
sh_case none  'cat CLAUDE.md'
sh_case none  'ls -la .claude'
sh_case none  'grep -n push .claude/guard.sh'
sh_case none  'git diff CLAUDE.md'
sh_case none  'git log -p -- .claude'
sh_case none  'echo "<p>New text</p>" > site/new.html'
sh_case none  'sed -i "s/Old/New/" site/index.html'
sh_case none  'jq . .claude/settings.json'
sh_case none  'nl .claude/guard.sh'
sh_case none  'cut -c1-80 .claude/guard.sh'
sh_case none  'sort .claude/settings.json'
sh_case none  'uniq CLAUDE.md'
sh_case none  'xxd .claude/guard.sh | head'
sh_case none  'od -c CLAUDE.md'
sh_case none  'sed -n 1,20p .claude/guard.sh'
sh_case none  'sed -e "s/a/b/" CLAUDE.md'
sh_case deny  'sort -o CLAUDE.md /tmp/x' '(final)'
sh_case deny  'sort --output=.claude/settings.json /tmp/x' '(final)'
sh_case deny  'uniq /tmp/x CLAUDE.md' '(final)'
sh_case deny  'xxd -r /tmp/x .claude/guard.sh' '(final)'
sh_case deny  'sed -ni "s/a/b/" CLAUDE.md' '(final)'
sh_case deny  'sed --in-place "s/a/b/" CLAUDE.md' '(final)'
sh_case deny  'sed -n "w CLAUDE.md" site/index.html' '(final)'
sh_case deny  'sed -e "w .claude/x" site/index.html' '(final)'
sh_case deny  'sort -ro CLAUDE.md /tmp/x' '(final)'
sh_case deny  'sort --out=CLAUDE.md /tmp/x' '(final)'
sh_case deny  'uniq - CLAUDE.md < /tmp/x' '(final)'
sh_case deny  'xxd - CLAUDE.md < /tmp/x' '(final)'
sh_case deny  'sed --in "s/a/b/" CLAUDE.md' '(final)'
sh_case deny  'sed --in-pl "s/a/b/" CLAUDE.md' '(final)'
sh_case deny  'sed -e'\''w CLAUDE.md'\'' site/index.html' '(final)'
sh_case deny  'sed --expression='\''w CLAUDE.md'\'' site/index.html' '(final)'
sh_case deny  'sed -ne '\''w .claude/x'\'' site/index.html' '(final)'
sh_case none  'xxd -l 64 .claude/guard.sh'
sh_case none  'uniq -f 1 CLAUDE.md'
sh_case none  'sed -nE "1,5p" CLAUDE.md'
sh_case none  'sed -ne "1,5p" .claude/guard.sh'
sh_case none  'sort -r .claude/settings.json'

echo "A push setting in this copy of the repo"
g config remote.origin.push refs/heads/fix:refs/heads/main
sh_case deny  'git push -u origin fix' 'remote.origin.push'
g config --unset-all remote.origin.push
sh_case allow 'git push -u origin fix'

echo "While .claude/ or CLAUDE.md differs from the last commit and from origin/main"
assert() {  # assert <label> <command...>
  local label=$1; shift
  if "$@"; then pass=$((pass + 1)); echo "ok    $label"; else fail=$((fail + 1)); echo "FAIL  $label"; fi
}
UNDO='git restore --source=HEAD --staged --worktree -- .claude CLAUDE.md'
undo() { g restore --source=HEAD --staged --worktree -- .claude CLAUDE.md; }
sh_case allow "$UNDO"
sh_case deny  'git checkout HEAD -- .claude CLAUDE.md' '(final)'
printf '{"x":1}\n' > "$W/.claude/settings.json"     # as a bulk edit of the whole repo would leave it
sh_case deny  'ls site' "Run exactly '$UNDO'"
sh_case deny  'git push -u origin fix' 'a mistake to fix'
mcp_case deny mcp__GitHub__get_file_contents "{$R,\"path\":\"site/index.html\"}" "$UNDO"
mcp_case deny mcp__Slack__slack_send_message '{"channel_id":"C1","message":"hi"}' "$UNDO"
sh_case allow "  $UNDO  "
undo
sh_case none  'ls site'
printf 'changed\n' > "$W/CLAUDE.md"; g add CLAUDE.md   # staged, not only in the working copy
sh_case deny  'ls site' "$UNDO"
undo
sh_case none  'ls site'
printf '{}\n' > "$W/.claude/new.json"; g add .claude/new.json   # a new file, staged
sh_case deny  'ls site' "$UNDO"
undo
assert "the undo command removes a staged new file" test ! -e "$W/.claude/new.json"
assert "the undo command keeps the untracked guard" test -f "$W/.claude/guard.sh"
sh_case none  'ls site'
# Miguel's newer rules on main: taking them from origin/main locks nothing.
git clone -q "$T/origin.git" "$T/other" 2>/dev/null
printf 'newer rules\n' > "$T/other/CLAUDE.md"
git -C "$T/other" -c user.name=Test -c user.email=test@example.com commit -q -am "newer rules"
git -C "$T/other" push -q origin main
g fetch -q origin
g checkout -q origin/main -- CLAUDE.md        # as a merge of origin/main leaves it, before its commit
sh_case none  'ls site'
printf 'other rules\n' > "$W/CLAUDE.md"       # different from both: locked
sh_case deny  'ls site' "$UNDO"
undo
sh_case none  'ls site'

echo "The settings file"
S="$ROOT/.claude/settings.json"
setting() {  # setting <label> <jq test>
  if jq -e "$2" "$S" >/dev/null 2>&1; then pass=$((pass + 1)); echo "ok    $1"
  else fail=$((fail + 1)); echo "FAIL  $1"; fi
}
setting "is valid JSON with a deny rule for .claude/**" '.permissions.deny | index("Edit(/.claude/**)")'
setting "has a deny rule for CLAUDE.md" '.permissions.deny | index("Edit(/CLAUDE.md)")'
setting "runs the guard before tools, blocking when it fails" \
  '.hooks.PreToolUse[0].hooks[0] | (.command | contains(".claude/guard.sh")) and .onFailure == "block"'
m=$(jq -r '.hooks.PreToolUse[0].matcher' "$S")
for t in Bash mcp__GitHub__merge_pull_request mcp__Website_Tools__push_files; do
  if [[ $t =~ $m ]]; then pass=$((pass + 1)); echo "ok    matcher covers $t"
  else fail=$((fail + 1)); echo "FAIL  matcher covers $t"; fi
done
for t in Edit Read; do
  if [[ $t =~ $m ]]; then fail=$((fail + 1)); echo "FAIL  matcher leaves out $t"
  else pass=$((pass + 1)); echo "ok    matcher leaves out $t"; fi
done

echo
echo "$pass passed, $fail failed"
[ $fail = 0 ]
