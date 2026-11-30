# Fold app wordmark

`fold-wordmark-{day,night}*.png` are 1x/2x/3x raster exports from
`home/slopcoder-glass-brand-v2/exports/logo-{day,night}.png`. They retain the
Brown Fold pile and rendered Allo glass type: black in day and white in night.
Artwork is a baked optical render, not a live refractive surface. Its loop-crown
alignment is built into the original image. `fold-pile-*` is a square transparent
in-app mark from the same source. Both live in
`Sources/Slopcoder/Resources/Images/`.

The app icons are generated from the high-resolution source in `assets/brand/`
by `scripts/generate-fold-icons.py`: the full set (light, dark, tinted) into
`App/Assets.xcassets`, and the single opaque PNG a Linux build can ship into
`App/AppIcon.png`. Native visual verification is still owed.

## Icons

Content icons are Kubai Icons (MIT), the web's set: `assets/icons/kubai/sprite.svg` is a copy
of the slopcoder repo's `src/SlopCoder.Web/wwwroot/icons/kubai/sprite.svg`, which
`home/slopcoder-prism/kubai-build.mjs` builds from the Kubai library's two-tone definitions.
`scripts/embed-kubai-icons.py` embeds it as drawing instructions
(`Sources/SlopcoderCore/Icons/BundledKubaiIcons.swift`), and `Kit/KubaiIcon.swift` draws them
on the device into a template image at the exact size and scale shown: the ink at full
strength, the light body at 40% (light) or 55% (dark), tinted by `foregroundStyle`. Masks
become knockouts and clip paths clips, so nothing is flattened. See `AGENTS.md` for how to add
one.

## Glyphs

`Sources/Slopcoder/Resources/Images/{sessions,routines,artifacts,usage,settings}*.png`
and `{github,forgejo,git}*.png` are 24/48/72px renders of `assets/icons/*.svg` (the
forge marks are the simple-icons paths the web's `GitServiceIcon.razor` draws).
They are template images: `Glyph`/`GlyphMark` and `GitMark` in `Kit/Controls.swift`
tint them at render. The five page glyphs are older, single-colour art on a 24 grid, not
Kubai's drawings; the tab bar still uses them. `usage*.png` is no longer drawn anywhere (the
Settings row that replaced the Usage tab uses Kubai's `chart-bar`). The tab bar, the session list, artifact tiles and the git
accounts in Settings → Connections draw them, as the web and the React Native app did.
