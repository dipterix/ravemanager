# Where the launcher's page frame comes from

The RAVE launcher's page frame is copied from rave-pipelines
(https://github.com/rave-ieeg/rave-pipelines), MIT license, by
`installer/macos/tools/refresh-launcher-frame.sh`. Do not edit the copied
files: run that script again instead.

- rave-pipelines commit: `818f26f16aa858e02c8f78842b9ac8068509c79b`
- The JavaScript and CSS in `www/shidashi/js/` and `www/shidashi/css/` are
  built (minified, with esbuild; see `esbuild.config.mjs` and `package.json`
  in rave-pipelines) from rave-pipelines' `src/` folder at that commit:
  https://github.com/rave-ieeg/rave-pipelines/tree/818f26f16aa858e02c8f78842b9ac8068509c79b/src
  The source maps next to them (`index.js.map`, `shidashi.css.map`) hold
  the same sources.

Copied files:

- `index.html`, with two edits: the navbar's links became
  `{{ launcher_navbar() }}`, and `{{ launcher_statusbar() }}` and
  `{{ launcher_terminal() }}` follow the content wrapper
- `views/header.html`, with one edit: the Font Awesome stylesheet from a
  CDN is left out, so no page loads anything from the network (shiny serves
  its own copy of Font Awesome)
- `views/404.html`
- `views/500.html`
- `views/accordion-item.html`
- `views/card-tabset.html`
- `views/card.html`
- `views/card2.html`
- `views/footer.html`
- `views/info-box.html`
- `views/menu-item-dropdown.html`
- `views/menu-item.html`
- `views/preview.html`
- `www/favicon.ico`
- `www/shidashi/css/shidashi.css`
- `www/shidashi/css/shidashi.css.map`
- `www/shidashi/js/index.js`
- `www/shidashi/js/index.js.map`
- `www/shidashi/img/header-bg.png`

Everything else in this folder is the launcher's own: `global.R`, `server.R`,
`modules.yaml`, `start-launcher.R`, `R/`, `modules/` and `www/launcher/`.

`www/launcher/rave-neuroimage.webp`, the cover of NeuroImage with the RAVE
paper on About, is a copy of
https://rave.wiki/images/abstracts/rave-neuroimage.webp (SHA-256
`d8ae6ac82d4c72ab1dc679668023bd74f8e4b82ed6bfa8f87ae996a21956c895`), kept
here so that About loads nothing from the network.
