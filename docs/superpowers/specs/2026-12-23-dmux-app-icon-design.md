# dmux app icon (DMX-9)

## Intent

dmux was built with upstream's Nightly icon, and at launch it replaced its Dock
icon with cmux's own light or dark image. With both apps running, their Dock
icons were identical. dmux needs an icon of its own, in the neon outline style
of the icon set Devon uses for other apps.

## Approaches

1. **Chosen: replace the `AppIconDark` and `AppIconLight` images in the fork and
   add an `AppIcon-Dmux` set for the build.** The Dock, the Settings previews and
   the light/dark switch already load those names, so no Swift changes. Tagged
   dev builds also show the dmux icon while running.
2. Separate image names chosen in Swift. Leaves dev builds alone, but adds fork
   edits in several files that upstream cherry-picks could conflict with.

## Design

- The drawing is a neon "D" with a prompt chevron inside: white line, cyan glow,
  faint inner outline, black tile. Light mode uses the same drawing on white.
- `scripts/dmux/generate-icon.py` draws every file from shapes in the script.
  Nothing is copied from the third-party icon set, because this repository is
  public.
- 16 and 32 pixel versions have a larger "D", heavier cyan lines and a
  single-stroke chevron. A scaled-down copy of the large drawing is unreadable.
- The built-in icon is the black tile only. Given light and dark versions,
  macOS 27.3 drew the light one for Finder with the system in dark mode.
- `scripts/dmux/build-and-install.sh` builds with `AppIcon-Dmux`.

## Non-goals

- A setting to choose between icon styles: DMX-12.
- A custom Finder icon written at runtime. `AppBundleIconPersistencePolicy`
  allows it only for official cmux, because it modifies the signed bundle.
