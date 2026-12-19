# Chinese reader fonts

The two WOFF2 files come from [LXGW WenKai Regular v1.530](https://github.com/lxgw/LxgwWenKai/tree/v1.530/fonts/TTF). Both are web-only subsets under the [upstream SIL Open Font License](OFL.txt). Eddy serves the license at `/assets/wenkai-OFL.txt`.

The common subset covers the unified Han block and Chinese punctuation. The extended subset loads on demand. Latin text uses the existing system font stack.

To regenerate, use FontTools 4.69.1 with Brotli 1.2.0 or later. From this directory, supply the upstream `LXGWWenKai-Regular.ttf` and run the following commands.

```sh
pyftsubset LXGWWenKai-Regular.ttf --flavor=woff2 --no-hinting --name-IDs='*' \
  --unicodes='U+3000-303F,U+3100-312F,U+31A0-31BF,U+4E00-9FFF,U+FE10-FE1F,U+FE30-FE4F,U+FF01-FF60,U+FFE0-FFE6' \
  --output-file=wenkai-1.530-cjk.woff2
pyftsubset LXGWWenKai-Regular.ttf --flavor=woff2 --no-hinting --name-IDs='*' \
  --unicodes='U+2E80-2FFF,U+31C0-31EF,U+3400-4DBF,U+F900-FAFF,U+20000-3FFFF' \
  --output-file=wenkai-1.530-ext.woff2
```

When updating the font, copy the matching upstream `OFL.txt` and change the versioned filenames in `web.css`, `src/web.rs` and `tests/web.rs`. Browsers cache these files for a year.
