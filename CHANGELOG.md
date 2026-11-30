# Changelog

## 1.1.3 -- 2026-11-30

Dynamic text in the panel and model picker is now rendered explicitly as
plain text, so project names, paths and subprocess errors cannot be interpreted
as QML rich-text markup.

Cached model catalogs now enforce the same 2,000-model limit as live results.
An invalid or oversized cache is rejected instead of being passed to the UI.
Regression and mutation coverage protects both the inclusive 2,000-model
boundary and the plain-text rendering rule.

## 1.1.2 -- 2026-10-16

Launched sessions now use OpenCode's `--standalone` flag, giving each window a
private server that exits with it. Previously the launcher opened every session
in its own transient uwsm/xdg-terminal-exec scope, while OpenCode V2's shared
background service (`serve --service`) detaches and persists; on window close
that service stayed behind in the scope's cgroup, keeping the scope -- and its
model/provider connections -- alive indefinitely. A private server has no reason
to outlive its window, so closing the window now tears it down cleanly.

## 1.1.1 -- 2026-10-15

Launching a selected model or agent now works with OpenCode V2. Selections are
passed through process-local `OPENCODE_CONFIG_CONTENT` instead of the removed
`-m` and `--agent` flags; OpenCode's configuration file remains untouched.

## 1.1.0 -- 2026-10-13

The model picker now shows loading and save states, initializes correctly
when its catalog arrives asynchronously, and makes opencode's default model
reachable from the keyboard. Model selections close only after a successful
store write, while store and launch failures remain visible to the user.

Starring a model now reuses the local catalog instead of contacting every
provider. Cached catalogs are validated before use and receive current star
state on every read. Internal grouping maps no longer inherit JavaScript
prototype keys, and second-window confirmation is limited to projects that
already have a running window.

## 1.0.1 -- 2026-09-03

The panel footer now carries the plugin's version, bottom right, in
the same muted styling the sibling `smartalb.vpn` widget uses. The
key legend to its left is hidden when there are no projects to which
it could refer; the version is not -- with nothing pinned yet is
exactly when you want to know which build is running.

## 1.0.0 -- 2026-09-02

First release. Projects come from a pinned config file and from opencode's
own session database; each project remembers one model. Starting a project
passes the model as `-m provider/model` -- `opencode.json` is never
written to. A project that is already running hands its app-id to
Omarchy's `omarchy-launch-or-focus`, which focuses the existing window
instead of starting a second one; `Shift+Enter` always starts a new
window.

The bar icon is the opencode logomark, drawn from rectangles rather than
a Nerd-Font glyph, so it stays crisp at any bar size and needs no glyph
from the installed font. Each project is a single row -- its name, or the
path shortened to its last three segments with the full path in a hover
tooltip -- with a running marker that sits outside the shortened text so
it is never elided away. The footer shows the four most-used keys; the
full table lives in the README.

The model picker groups models by provider behind a collapsible header
carrying a count, e.g. `opencode (64)`; a provider with enough structure
gets a further split into sub-groups (by the middle path segment for
three-segment ids, or the model name up to its first hyphen for two-segment
ids), applied only where it yields at least two sub-groups of at least two
members each. Row text drops whatever a header above it already states.
Search flattens every level into one list, matched against the full model
id. A `★ Favourites` group, present once a model is starred, sits above
the providers and stays expanded; starring does not remove a model from
its provider group.
