<!-- Open this pull request as a DRAFT while you iterate (fast CI set).
     Mark it "Ready for review" when you want the full macOS set and a review.
     See CONTRIBUTING.md › "CI and shared macOS runners". -->

## What and why

<!-- What does this change, and why? Link the issue: Fixes #… -->

## How it was tested

<!-- Commands you ran locally (ctest, swift test, build-gui.sh), devices or macOS versions tried. -->

## Checklist

- [ ] Builds and tests pass locally (`ctest`, `swift test`); changed C/C++ lines are clang-formatted
- [ ] New logic has unit tests; no test needs a USB device or root unless opt-in
- [ ] User-facing text is localized (C++: English + Chinese; app: all six languages)
- [ ] README / docs / AGENTS.md updated where behavior changed (new pitfalls in AGENTS.md section 7)
- [ ] Pushes were batched, and this PR stayed a draft while iterating
- [ ] No new macOS CI jobs or matrix entries (or: the reason is explained below)

## AI assistance

<!-- Was an AI assistant used? For what? (It must follow AGENTS.md.) Write "None" if not. -->
