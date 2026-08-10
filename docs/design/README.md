# Design references

Files here are **specs, not source.** Nothing in this directory ships, and
nothing here is built, bundled or linted.

| File | What it is |
|---|---|
| `metatraderx_dashboard_reference.jsx` | The dashboard screen in React + Tailwind, with a working light/dark toggle. The thing to *look at* when a Flutter widget's colour, spacing or hierarchy is in question. |

See [`../DESIGN_SYSTEM.md`](../DESIGN_SYSTEM.md) for the token table and the
five-screen breakdown.

## Why a React file in a Flutter repo

The product is `android_app/`. This file exists because a static spec that
renders is worth more than one that describes — you can open it, flip the
theme, and see whether the light palette actually holds up before committing a
Dart widget to it.

It is **not** a second implementation. It covers one screen, it has no state
beyond the theme toggle, and its data is a frozen snapshot.

## The rule that keeps it honest

`android_app/lib/core/theme/app_colors.dart` is the **source of truth for
colour**. The `TOKENS` object in the `.jsx` transcribes it verbatim.

`android_app/test/design_token_parity_test.dart` parses `TOKENS` out of this
file and asserts the hexes match `AppColors`. It runs inside the normal
`flutter test`, so a drifted hex fails the build rather than quietly rotting.
If you change a colour, change it in both places.

That test skips (rather than fails) when this file is absent, so checking out
`android_app/` on its own stays green.

Colours deliberately do **not** use Tailwind's palette names. `amber-500` is
not `#F59E0B`, `emerald-500` is not `#10B981`, and "close enough" is how a
design system drifts. Colour comes from the `TOKENS` object; Tailwind handles
layout and spacing only.

## CI

No workflow touches this directory. `flutter-ci.yml` and `android-apk.yml` are
`paths:`-filtered to `android_app/**`, and `vps-bridge-ci.yml` to
`vps_bridge/**`.

**If a repo-root `package.json`, ESLint or Prettier config is ever added**,
exclude `docs/design/*.jsx` from it. There is no JS toolchain at the repo root
today, and adding config files for a toolchain that does not exist would be
worse than the risk — but a future one would try to lint a file that imports
`react` and `lucide-react` from a project that depends on neither.
