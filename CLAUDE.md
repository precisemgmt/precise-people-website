# precisepeoplellc.com

The website of Precise People, Precise MGMT's HR side, built and kept by Alycia. The person you are working with is not technical: talk in plain words, do every technical step yourself, and never ask them to run a command. What is on `main` is live on precisepeoplellc.com, so every change is seen in a preview first.

The site is plain HTML, CSS and JavaScript in `site/`, with no build step: no frameworks, no packages, nothing to install. Netlify puts `site/` online as it is.

This repo is public: anyone can read every file and every branch, drafts included. Never put anything in it that is not meant for the public site, such as private staff details, pay, or anything else private; if the person asks for that, tell them why and leave it out. If something private was already pushed, tell them at once, take it out of `site/` on the branch that holds it (step 6), so its preview no longer shows it (if it is already live, undo the published change, below), and tell them it stays in the repo's history, readable by anyone, until Miguel removes it, so they should tell Miguel now.

## Each change

1. Start from the live site: `git fetch origin main`, then a new branch from `origin/main`, named for the change (for example `fix-contact-typo`). One change per branch.
2. Change only files in `site/`, and run every search and replace on `site/` only, never on the whole repo. Keep the look of pages already live unless the person asks to change it. If `site/_redirects` exists, never remove a rule from it: each one keeps an old link working.
3. Commit, then push the branch as its own command: `git push -u origin <branch>`.
4. Open a pull request into `main`. In a cloud session `gh pr` does not work, so use `gh api repos/precisemgmt/precise-people-website/pulls -f title='<what changed>' -f head=<branch> -f base=main`, or the GitHub connector's `create_pull_request`. If neither works, ask the person to press **Create PR** on the session's Changes card.
5. Give the person the preview link, `https://deploy-preview-<number>--precise-people-website.netlify.app`, where `<number>` is the pull request's number. Say in one or two lines what changed, and that the page shows "Not Found" until the preview is built, so they may need to wait a moment and reload.
6. If they want more changes, make them on the same branch and push again with the same `git push -u origin <branch>`; the same link updates.
7. Publish only after their clear yes for this change, such as "publish" or "put it live". A question, or "looks good?", is not a yes. Before you ask, read the pull request's head commit, `.head.sha` in `gh api repos/precisemgmt/precise-people-website/pulls/<number>` (or the connector's `pull_request_read`), so the merge publishes only what they saw. Then merge, naming that commit: `gh api -X PUT repos/precisemgmt/precise-people-website/pulls/<number>/merge -f sha=<head sha>`, or the connector's `merge_pull_request` with `expectedHeadSha` set to it. A permission box asks first; tell them to allow it if they want the change live. Once merged, it goes live on precisepeoplellc.com.

## Undoing a published change

On a new branch from `origin/main`, revert the published change: `git revert -m 1 <merge commit>` when it was merged as a merge commit, or `git revert <commit>` when it was squashed into one commit. Then steps 3 to 7: the preview, their yes, the merge.

## When the guard refuses

Its message says which of two kinds the refusal is:

- **"a mistake to fix, then try again"**: do what the message says (for example push with `git push -u origin <branch>`, bring the branch up to date with main, or undo a change that slipped into `.claude/` or `CLAUDE.md` with exactly the command the guard's message gives), then try again.
- **"final"**: stop, tell the person plainly what happened, and do not try another way. It needs Miguel. Pushing to `main`, changing `.claude/` or `CLAUDE.md`, changing files outside `site/` and removing redirect rules are final.

## Never

- Never touch `.claude/` or `CLAUDE.md`. They hold this repo's safety rules, and only Miguel changes them.
- Never push to `main`, change files outside `site/`, or merge without the person's yes.
