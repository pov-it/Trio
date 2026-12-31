# Trio — project instructions for Claude

## Shipping a build (do this without being asked to re-explain)

When the user asks for a new version, wants to "use this version in my build", or wants to validate that the
code compiles for TestFlight, build it on **Codemagic**. GitHub Actions often gets no Mac for this repo, so it
is only used for the free checks beforehand. Full details, scripts and troubleshooting: the Hermes skill
`trio-app-development` (`references/builds-and-signing.md`) and `fastlane/codemagic.md`.

1. **Commit** the relevant source on the current feature branch.
   - Always include the Swift app changes under `Trio/Sources/...`.
   - **Exclude** bulky eval datasets (`eval/foodbd/`, `*.csv`, `*.pdf`, `*history*.json`, `files.json`),
     submodule "modified content" (dirty working trees, unrelated) and `.claude/worktrees/`.
   - Stage explicit paths; never `git add .` / `-A`. Conventional commit message, no Claude attribution.
2. **Push** to `origin` (`pov-it/Trio`) on the current branch. Never force-push.
3. **Check without a Mac** (about two minutes, free):
   `gh workflow run "4. Build Trio" --repo pov-it/Trio --ref <branch> -f check_only=true`.
   Continue only when it succeeds for the pushed commit. If the workflow is disabled, leave it disabled and say so.
4. **Build**: start the workflow **Trio to TestFlight** for the branch on
   https://codemagic.io/app/6b364efd7b804371b5a13064/settings in the user's own Chrome (he is signed in there).
   Pick the branch, not an old commit. Never build on GitHub and Codemagic at the same time: both use the
   same build number and one upload fails.
5. **Monitor until done** — mandatory. Use the skill's `scripts/watch_codemagic.ps1`. A build takes 20 to
   30 minutes of the 250 free minutes per month.
6. **On success**: read the step "Upload to TestFlight". Only "Successfully finished processing the build
   <version> - <number>" means it is in TestFlight. Report that number.
7. **On failure**: read the log (`scripts/read_codemagic_log.ps1`), fix the root cause in source, and start again
   at step 1. Bail to the user after 5 attempts, when the same error returns after 2 fixes, or when the cause is
   signing, secrets or the build service.

## Branches

- `feature/meal-research-nightscout` holds the newest version: Trio 1.1, FoodFinder and the research export.
  Check `git log` and open PRs before assuming this is still true.
- `feature/ai-insights` and `feature/ai-insights+oref-swift` are the older experiment branches.

## Environment notes

- Host is **Windows**. There is no `xcodebuild`; a full compile only happens in a Codemagic build. Typecheck and
  test parts of the code first with the Linux Swift toolchain in WSL (see the skill).
- iOS deployment target is **17.6**; use the zero-parameter `.onChange(of:) { ... }` form.
- Remotes: `origin` = `pov-it/Trio` (our fork), `upstream` = `nightscout/Trio`.
