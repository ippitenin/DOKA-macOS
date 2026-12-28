# Contributing to DOKA for macOS

<p><a href="CONTRIBUTING.ru.md">Русская версия</a></p>

Thanks for taking an interest. This is a small project with a few firm conventions — most
of them exist because something broke once. Please read this before opening a pull request.

## Getting set up

You need **macOS 15 or newer and Xcode 26 or newer**. The package declares
`swift-tools-version: 6.2` (one of its dependencies requires it too), and the Liquid
Glass APIs need the macOS 26 SDK — on an older toolchain the build fails while resolving
dependencies, before a single file is compiled.

```bash
git clone https://github.com/ippitenin/DOKA-macOS.git
cd DOKA-macOS/DOKA-app
swift build                # quick compile check
scripts/build-shaders.sh   # Metal shaders of the recording panel (build.sh runs it for you)
./run.sh                   # release build, sign, install to ~/Applications, launch
```

`./build.sh` signs with a self-signed **“DOKA Dev”** certificate — see
[`scripts/make-dev-cert.md`](DOKA-app/scripts/make-dev-cert.md) (or with a Developer ID
certificate, if your keychain has one). Note that re-signing
resets macOS TCC permissions, so you will be re-granting microphone and accessibility
access fairly often while developing. Builds that are not signed with Developer ID ship
without the update feed (`build.sh` strips `SUFeedURL`), so your own build never replaces
itself with the official one; the update flow itself is tested as described in
[`Update/CLAUDE.md`](DOKA-app/Sources/DOKA/Update/CLAUDE.md).

Architecture, invariants and the reasoning behind the odd-looking bits are documented in
[`CLAUDE.md`](CLAUDE.md) and in the per-area `CLAUDE.md` files next to the code (the root file
has a map). It is worth reading the one relevant to your change — many
“obvious improvements” have already been tried and reverted.

## Verification gates

The pure logic is covered by tests in `Tests/DOKATests` — more than 1,100 checks that run in
a few seconds. Everything else (audio capture, pasting, Keychain, the recorder panels)
needs a real Mac with real permissions, so it is verified by hand. Five gates:

1. `swift build` — must finish with **no warnings**.
2. `swift test` — all green. Add tests for any pure logic you touch.
   Touching `Shaders/*.metal`? Run `scripts/build-shaders.sh` first: SwiftPM does not compile
   `.metal`, and without that step the build silently keeps the previous shader.
3. `plutil -lint` on both `Localizable.strings` files (and both `InfoPlist.strings` if you
   touched them). `swift build` does **not** validate `.strings` syntax — a broken file
   compiles fine and fails at runtime.
4. `./build.sh` — the release build must sign successfully.
5. A manual smoke pass over whatever you touched. [`SMOKE.md`](SMOKE.md) lists what to check per area.

**Gates 1–3 run automatically on every pull request** (`.github/workflows/build.yml`).
Run them locally before pushing to get the answer in seconds instead of minutes:

```bash
swift build
swift test
./scripts/check-localization.sh
```

`check-localization.sh` verifies that the Russian and English key sets match, that
placeholders (`%@`, `%ld`, …) agree between them, that every key used via `L(...)` exists,
and that no dead strings accumulate. If you add a key that is assembled dynamically, add
its prefix to `DYNAMIC_PREFIXES` in the script — otherwise it will be reported as dead.

Gates 4 and 5 stay manual: CI has no signing certificate and cannot click through the app.

**Live smoke of the local models.** `Tests/DOKATests/LiveSmokeTests.swift` drives the
downloaded models end to end on speech synthesised with `say`: Whisper with the “Auto”
language (Russian speech must stay Russian, not turn into an English translation), a clip shorter
than a second and a file with a long pause, GigaAM on
Russian, English and mixed speech and on a recording longer than its 30-second window, Parakeet
word timings and sentence splitting, Parakeet with local speaker separation on a two-voice
dialogue, local AI analysis into a PDF (in one pass and in parts) and import of the
installed Memento templates. It is skipped unless `DOKA_SMOKE=1`, so CI and a plain
`swift test` stay fast; run it after touching a local-model dependency or engine:

```bash
DOKA_SMOKE=1 swift test --filter LiveSmokeTests
# the language model can come from elsewhere:
DOKA_SMOKE=1 DOKA_SMOKE_LLM=/path/to/Qwen3.5-4B-Q4_K_M.gguf swift test --filter LiveSmokeTests
```

A test whose model is not downloaded is skipped with the reason. It covers the engines, not
the UI: pressing a global hotkey, recording from the microphone and pasting still need a
manual pass.

One trap when writing tests: anything that goes through `L(...)` — speaker display names,
role validation messages — depends on the bundle language. Assert on structure or numbers,
not on a particular translation.

Pure logic (`ReplacementEngine`, `TranscriptFormatter`, `LightMarkdown` and the like) is
written to be testable and can also be checked by a separate harness that compiles the real
sources.

## Conventions

- **Code and comments are written in Russian.** Keep new code consistent with what is
  already there.
- **Every interface string goes through `L("key")`**, and the key must exist in *both*
  `Sources/DOKA/Resources/ru.lproj/Localizable.strings` and `en.lproj/`. No hardcoded
  user-facing text.
- **The design system is the source of truth.** Colours, radii, spacing and animations come
  from the `DS` tokens in `UI/DesignSystem/`; glass surfaces go through `glassSurface()`.
  Do not hardcode colours or magic numbers in new UI.
- **Dependency pins are deliberate — do not loosen them, and never commit the result of a
  blind `swift package update`.** A bump is verified with a full `./build.sh`, the live smoke
  (`DOKA_SMOKE=1`, see above) and a manual pass over the affected local models — `swift build`
  alone will not catch a release regression.
  - **WhisperKit stays on the 1.2.x line** (`.upToNextMinor`) and **FluidAudio is pinned
    `exact: "0.17.5"`** (with its `NemoTextProcessing` trait turned off — that is why the
    manifest is tools-version 6.2). The old pins (WhisperKit 0.18.x, FluidAudio 0.15.5) date
    from the universal (arm64 + x86_64) build, which newer versions broke. DOKA is now built
    for arm64 only, so that reason is gone, but moving either one is a separate change with
    its own smoke pass. FluidAudio’s “patch” releases are not patches (0.15.5 → 0.15.7 is
    237 files) — that is why its pin is exact.
  - **llama.cpp is a `binaryTarget` pinned to one release (`b11429` = v0.6.0) by url + checksum.**
    Upstream ships several releases a day and changes the C API without semver. Its macOS
    slice is universal; `build.sh` strips x86_64 from it. Moving it means a new checksum, a
    full `./build.sh` and a smoke pass over AI analysis.

  `Package.swift` carries the full reasoning next to each pin — read it before changing one.
- Commits follow conventional commits with a Russian description: `feat:`, `fix:`, `docs:`,
  `chore:`.

## Reporting bugs

Include your macOS version, your Mac’s chip (M1, M2, …), which recognition
service you were using, and what you expected to happen. If it involves a crash, Console
output helps.

**Never paste an API key into an issue.** Keys live in the Keychain precisely so they do not
end up in text.

## Contributor license grant

By submitting a pull request you agree that your contribution is licensed under GPL-3.0,
and you grant the project author (Ilya Pitenin) a non-exclusive, perpetual, worldwide,
royalty-free right to use, modify, sublicense and distribute your contribution, including
under a different license.

This keeps it possible to relicense the project or ship it through the Mac App Store
without collecting signatures from every past contributor. Your contribution remains
available under GPL-3.0 regardless — this grant adds a permission, it does not take one
away.
