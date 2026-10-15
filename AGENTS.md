# Festy: instructions for coding agents

This repo is already documented for agents. Read these, in order, before changing anything:

1. `CLAUDE.md`: layout, commands and conventions; the simulator flags and recipe are in `docs/simulator.md`. It applies to every agent, not only Claude Code.
2. `plan.md` sections 0 to 4, then the phase you are working on. **`plan.md` is the roadmap.**
3. For Festival Studio (`tools/festival-studio/`): the "Phase 8 status and handoff" subsection under Phase 8 in `plan.md`, then `tools/festival-studio/README.md`.

## Rules that matter most
- One phase (or one Phase 8 step) per session. End with a Progress log line in `plan.md` and a commit; push only when Natan says so in the chat.
- A phase is done only when `swift test` passes, the app builds, and its checks pass. Log anything you could not check (real phone, live network, simulator-only limits) as UNVERIFIED rather than claiming it works.
- Never hand-edit `Festy.xcodeproj`; run `xcodegen generate`.
- Do not deploy Firebase rules, and do not commit private festival maps (`tools/festival-studio/local/`, `Festivals/coachella-*/` are git-ignored). Ask first.
- Studio tests: `node --test "tools/festival-studio/*.test.mjs"` (quote the glob).
- Studio is plain ES modules with no build step; libraries come from CDNs only. No new Swift packages or CocoaPods without asking.
