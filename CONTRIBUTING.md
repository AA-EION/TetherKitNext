# Contributing to TetherKitNext

Thanks for helping. TetherKitNext is a macOS app plus a user-space RNDIS
driver, maintained by Issen Software Group. This guide covers how to build it,
what a good change looks like, and how we keep CI fast and fair to everyone
else who shares GitHub's macOS runners.

By taking part you agree to the [Code of Conduct](CODE_OF_CONDUCT.md).
Security problems go through [SECURITY.md](SECURITY.md), never a public issue.

## Before you start

* **Bugs**: open an issue with the bug form (macOS version, app version, phone
  or device, and the log from the app's **Activity** page).
* **Features**: open an issue first for anything larger than a small fix, so we
  can agree on the approach before you spend time on it.
* **Read [AGENTS.md](AGENTS.md)** before changing code. Despite the name it is
  the project's working memory for humans and AI agents alike: verified facts
  about macOS (BPF, `feth`, libusb), coding conventions, and a list of pitfalls
  that were each expensive to find.

## Building and testing

Requirements: a Mac with macOS 15 or later and Xcode 26 to build (the app runs on macOS 14+), CMake 3.24+, and libusb
(`brew install libusb`, or `scripts/build-libusb.sh` for the pinned universal
build). No phone and no root are needed for the default tests.

```bash
cmake -S . -B build -DTETHERKITNEXT_WARNINGS_AS_ERRORS=ON && cmake --build build -j
ctest --test-dir build --output-on-failure
TETHERKITNEXT_LIB_DIR=$PWD/build/lib swift test --package-path gui
./gui/Scripts/build-gui.sh            # dist/TetherKitNext.app (ad-hoc signed)
```

Root-only cases (creating a real `feth` pair) are opt-in:

```bash
sudo TETHERKITNEXT_ROOT_TESTS=1 build/bin/tetherkitnext_tests --test-suite=net.feth
```

More commands, including ThreadSanitizer and benchmarks, are in AGENTS.md
section 8.

## What a good change looks like

* **Small and focused.** One topic per pull request. Refactors go in their own PR.
* **Tested.** New logic gets a unit test (doctest for C++, XCTest for the
  Swift `TetherKitNextIPC` / `TetherKitNextUIModel` layers). Tests must not
  need a USB device or root unless they are opt-in like the `feth` cases.
* **Formatted.** Changed C/C++ lines must be clean under clang-format 18
  (the Lint workflow blocks otherwise):
  `git clang-format --binary clang-format-18 --extensions c,h,cc,cpp,hpp --diff origin/main`
* **Localized.** No user-facing string literals in code. C++ strings go in
  `include/tetherkitnext/common/messages.def` (English and Chinese); app
  strings go in `gui/Sources/TetherKitNextIPC/LocalizedStrings.swift` in all
  six languages. Placeholders must match in every language.
* **Hot path rules.** No allocation, exceptions or `std::expected` on the data
  path (AGENTS.md section 4).
* **Documented.** Update README, docs/ or AGENTS.md when behavior changes. A
  new non-obvious trap goes into AGENTS.md section 7 as a pitfall.
* **Clean comments and docs.** Comments explain why, not what or when: no change
  history, issue numbers as explanations, banners or "this machine". Docs describe
  the present and keep each fact in one place. Never commit secrets, personal paths
  or generated files. The full rules are in AGENTS.md section 11; check
  comment-only cleanups with `scripts/check-comment-only.py`.
* **Commit messages** follow Conventional Commits (`feat(gui): …`,
  `fix(core): …`, `ci: …`, `docs: …`).

## CI and shared macOS runners

GitHub's macOS runners are shared and scarce: an account can run only a few
macOS jobs at once, and at busy times jobs queue for a long time. Every
unnecessary macOS job delays other projects too. Our CI is built so that
**nothing is checked less before a merge or a release**, but nothing runs that
does not need to:

| When | What runs on macOS |
|---|---|
| Docs-only change (Markdown, `docs/`) | Nothing |
| Push to a **draft** pull request | Fast set: macOS 26 build, unit tests and `feth` ABI tests, plus the universal app and DMG (2 jobs) |
| PR marked **ready for review**, pushes to it, `main`, weekly, manual runs | Full set: macOS 15, 26, 15-Intel and 27, Intel install test, macOS 27 GUI, ThreadSanitizer, CodeQL, clang-tidy (when C++ sources changed) |
| DMG layout scripts changed | Plus the Finder DMG check |
| `ui-snapshots` label or manual run | UI screenshots of both layouts |

What we ask of everyone, people and AI agents alike:

1. **Open pull requests as drafts** and keep them draft while you iterate.
   Mark them **ready for review** only when you want the full set and a review.
2. **Batch your pushes.** Commit as often as you like, but push a set of
   related commits together, not every small step. Each push to a ready PR
   runs about a dozen macOS jobs.
3. **Run the checks locally first** (build, `ctest`, `swift test`,
   clang-format). CI confirms; it is not the place to find typos.
4. **Docs-only commits**: CI already skips the macOS jobs, and you can add
   `[skip ci]` to the commit message to skip CI entirely.
5. **Don't re-run macOS jobs** to check a cosmetic change, and don't use
   "Re-run all jobs" when one job failed: re-run only the failed job.
6. **Ask for UI screenshots on purpose**: add the `ui-snapshots` label once
   your UI changes are done, not on every push.
7. **New macOS jobs or matrix entries need a reason** in the pull request
   description. Prefer Linux for anything that doesn't need macOS
   (formatting, Actions and Python analysis, scripts).

The **CI result** check sums up each run and is the one to wait for. On a draft
PR it passes on the fast set; the full set runs when the PR is marked ready.

## AI-assisted contributions

AI coding assistants are welcome. The contributor who opens the pull request is
responsible for every line in it, as with any other code:

* Make sure the assistant reads and follows [AGENTS.md](AGENTS.md), including
  the CI policy above (section 10 there).
* Review and run the change yourself before you mark it ready.
* Say in the pull request description that an assistant was used and for what.
* No bulk or automated pull requests (mass refactors, drive-by "fixes"
  across many files) without an agreed issue first.

## Licence

TetherKitNext is MIT-licensed (see [LICENSE](LICENSE) and
[NOTICE.md](NOTICE.md)). By contributing you agree that your contribution is
licensed under the same terms.
