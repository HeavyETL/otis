# Webpage working plan

## Accepted invariants
- The page remains a restrained, narrow, single-column product explanation and installation path.
- The narrow layout remains usable across supported widths. At small widths, content may wrap, navigation may wrap, and the command may scroll while Copy remains available.

## Build workflow
Edit only the sources listed in `webpage/config.yaml`. Do not hand-edit `webpage/index.html` or archived snapshots.

The shared Histos watcher is already running and regenerates `webpage/index.html`
after every source change. NEVER run `build.sh`, `histos`, or any other manual
rebuild command during normal work. Verify changes against the live page at
`http://0.0.0.0:8733`.

Run a manual build only when the live page is unavailable or demonstrably stale.
State that reason before running it.

Keep `pack.runtime.enabled: false` unless the page intentionally adopts the Histos runtime. Histos resolves local paths from its working directory and does not rewrite nested asset paths.

## Verification after a change
Verification depends on who is doing the work.

### Main agent in direct conversation with the user
The user is the visual and behavioral verifier. The main agent MUST NOT open,
inspect, screenshot, reload, or interact with the live page unless the user
explicitly asks for that exact verification. After a rendered change, ask the
user to check it when confirmation is needed. Treat the user's observations as
authoritative and edit from them without independently checking.

A successful source edit is sufficient for trivial or mechanical changes. Do
not use browser tools to confirm CSS, computed styles, hover states, pressed
states, animation, layout, or generated output while the user is present.

### Subagents
Subagents do not have the user's live visual feedback. When a subagent changes
rendered appearance or behavior, it MUST verify the actual page at
`http://0.0.0.0:8733` before completing its task. It must exercise the changed
interaction and inspect the affected states, widths, focus, wrapping, overflow,
cancellation, and reduced motion as applicable. Copy changes require success
and failure checks.
