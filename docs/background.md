# Set a background image in Nagi

Add the following settings to `~/.config/nagi/config.toml` and start Nagi.
If `XDG_CONFIG_HOME` is an absolute path, use `$XDG_CONFIG_HOME/nagi/config.toml` instead.

```toml
[background]
image = "~/Pictures/wallpaper.jpg"
opacity = 0.15
fit = "cover"
position = "center"
```

Only `image` is required. The example shows the defaults for the other three settings.
Use an absolute path, a path that starts with `~/`, or a path relative to the configuration file.
To disable the image, omit `image` or set `image = ""`.

Nagi supports local files in any format that ImageIO on macOS can read, including PNG and JPEG.
For animated images, Nagi displays the first frame.

## Choose how the image fits

| `fit` | How Nagi displays the image | Best for |
| --- | --- | --- |
| `cover` | Fills the area without changing the aspect ratio and crops any overflow | Photos without margins |
| `contain` | Shows the full image at its original aspect ratio and fills gaps with the theme's background color | Artwork with details near the edges |
| `none` | Maps each image pixel to one pixel on the drawing surface | A small logo in a corner |
| `stretch` | Scales the width and height independently to fill the area | Gradients or other images that can stretch |
| `tile` | Repeats the image at its original size in both directions | Seamless patterns |

Use `position` to choose the anchor point.
For example, combine `cover` with `top-center` to keep the top of a photo in view.
To place a logo in the lower right corner, use `none` with `bottom-right`.

| Left | Center | Right |
| --- | --- | --- |
| `top-left` | `top-center` | `top-right` |
| `center-left` | `center` | `center-right` |
| `bottom-left` | `bottom-center` | `bottom-right` |

Nagi divides the width and height of the available area by the corresponding image dimensions.
For `cover`, Nagi uses the larger ratio to scale both dimensions.
For `contain`, it uses the smaller ratio.
The same calculation applies when the window is taller than it is wide.

For example, center a 1600 × 900 photo in a 1200 × 900 area.
With `cover`, Nagi crops 200 pixels from each side.
With `contain`, Nagi scales the photo to 1200 × 675, leaving a total of 225 pixels above and below it.

## Keep text readable

Set `opacity` to a value between 0 and 1.
At 0, you see only the theme's background color. At 1, the image retains its original opacity.
Nagi multiplies each pixel's alpha value by `opacity`.
For example, a pixel with 50% opacity appears at 10% opacity when you set `opacity = 0.2`.

This setting leaves the text, cursor, highlights with explicit background colors, and window opacity unchanged.

Nagi positions the image across the entire editor grid.
The image stays in place when you split the window, scroll, or zoom in one split.
Floating windows and the outer `window_padding` area keep their usual background color.

## Change the background while Nagi is running

Run these `:lua` commands in Nagi's Neovim session.
Lua resolves relative image paths against Neovim's current working directory.

```vim
:lua nagi.g.background_image = '~/Pictures/wallpaper.jpg'
:lua nagi.g.background_fit = 'contain'
:lua nagi.g.background_position = 'top-center'
:lua nagi.g.background_opacity = 0.25
```

Set `nagi.g.background_image = ''` to remove the image.
Assign `nil` to any setting to restore its startup value without changing the others.

If Nagi cannot read the image at startup, it uses the usual background.
If you switch to an unreadable image while Nagi is running, the previous image stays in place.

## Related settings in other apps

[WezTerm's background settings](https://wezterm.org/config/lua/config/background.html) multiply the image's alpha values by the opacity setting and let you adjust scale and position separately.
[Wallpaper settings in macOS](https://support.apple.com/en-us/guide/mac-help/mchlp3013/mac) also let you choose the image size and position.
Both designs influenced Nagi. As in [Ghostty](https://ghostty.org/docs/config/reference#background-image-fit), you can choose any of the nine anchor positions with any fit mode.
