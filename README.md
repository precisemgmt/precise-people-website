# precisepeoplellc.com

The website of Precise People, Precise MGMT's HR side, built and kept by Alycia with Claude Code. Hosted on Netlify (team "William Clanton's team", site precise-people-website). The site is plain HTML, CSS and JavaScript, with no build step.

This repo is public: anyone can read it. Nothing goes in it that is not meant for the public site.

## What is here

- `site/`: the website, and the only folder Netlify publishes (publish directory `site`, no build command).
- `CLAUDE.md`: the steps a Claude session follows to change the site: a branch, a pull request, the Deploy Preview link, and a merge only on the person's yes.
- `.claude/settings.json` and `.claude/guard.sh`: the guard Claude Code runs before each shell command and connector tool, and the deny rules that keep Claude's file tools out of `.claude/` and `CLAUDE.md`. What the guard allows, refuses and asks about is listed at the top of `guard.sh`.- `test/guard-test.sh`: the guard's test. Run `bash test/guard-test.sh`; it needs bash, git and jq, and reaches nothing online.

What is on `main` is live: merging a pull request publishes it, and each pull request gets a Deploy Preview first. Miguel merges changes outside `site/` himself on github.com.

## Rolling back

A rollback is a revert in this repo. A rollback in Netlify alone does not hold: with Git and auto publishing on, the next merge publishes over it, because the bad change is still on `main`.

1. **If the site must be fixed at once** (Miguel, in Netlify): open the site's Deploys, open the last good deploy and press **Publish Deploy**. Then, in the Deploys list, select **Lock to stop auto publishing**, so nothing new goes live meanwhile.
2. **Undo the change:** in a Claude session on precise-people-website, ask Claude to undo it. It reverts the change on a branch and opens a pull request; check the preview and allow the merge box, as for any change. A revert that would remove redirect rules (undoing a change that added some) is refused by the guard and goes to Miguel, to merge on github.com; Publish Deploy and the lock in step 1 cover the gap meanwhile.
3. **If you locked it in step 1:** once the revert is merged and its deploy has built, unlock auto publishing in the Deploys list, and check that the newest deploy is the published one; if it is not, press **Publish Deploy** on it.
