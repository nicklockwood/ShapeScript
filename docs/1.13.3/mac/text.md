Text
---

The `text` command can be used to generate individual words, lines, or whole paragraphs of text. You use the `text` command as follows:

```swift
text "Hello, World!"
```

To create multiline text you can use the `\n` line-break sequence:

```swift
text "The quick brown fox\njumps over the lazy dog"
```

Or place each line of text on its own line within the file, surrounded by quotes:

```swift
text {
    "The quick brown fox"
    "jumps over the lazy dog"
}
```

The output of the `text` command is a series of [paths](paths.md), one for each character or *glyph* in the text:

![Text](../../images/text.png)

You can use the `fill` or `extrude` commands to turn these paths into a solid mesh (see [builders](builders.md) for details):

![Solid Text](../../images/solid-text.png)

## Interpolation

For your convenience, the text command will automatically convert numeric values to their character representation. The following displays the numbers 1 to 5 as 3D text:

```swift
for i in 1 to 5 {
    extrude text i
    translate 1
}
```

![Numbers](../../images/numbers.png)

You may find that in some cases you need to compose some text dynamically from several source values. ShapeScript has a feature called [string interpolation](https://en.wikipedia.org/wiki/String_interpolation), whereby values can be inserted into a larger body of text.

To use string interpolation, simply pass multiple values to the `text` command and they will be concatenated together:

```swift
define apples 5
define pears 3
text "Bob has " apples " apples, and " pears " pears"
```

Text values are concatenated without spaces, so if you require spaces you should include them explicitly inside quotes:

```swift
text "Good" "bye" // becomes "Goodbye"
text "Hello " "World" "!" // becomes "Hello World!"
```

For your convenience, non-text values will be spaced-out automatically. If you wish to remove the spaces, you can place an empty string literal between them:

```swift
text 1 2 3 // becomes "1 2 3"
text 1 "" 2 "" 3 // becomes "123"
```

**Note:** Spaces *between* values make no difference to the output, so feel free to space them as you wish. These are all equivalent:

```swift
text "We're number "1"!"
text "We're number " 1"!"
text "We're number " 1 "!"
text "We're number "           1            "!"
```

## Inline Styling

Use nested `text` blocks to change the color, font, or other text attributes within a line. This example draws “Hello World” on one line with “World” in red:

```swift
text {
    text "Hello "
    text {
        color red
        "World"
    }
}
```

Use `size` to change the font size in a nested `text` block. A size of `0.6` lays out those characters at 60% of the normal font size. Use `offset` to move the characters after layout, for example to raise a superscript:

```swift
text {
    "x"
    text {
        size 0.6
        offset 0 0.25
        "2"
    }
}
```

![Text superscript using nested text size and offset](../../images/text-superscript.png)

The outer `size` scales the finished text. When the text follows an `along` path, the inline offset uses the same path-relative directions as the outer offset. The two offsets are added together.

## Text Decorations

Use `decoration` inside a `text` block to draw a line below, above or through the text. You can combine `underline`, `overline` and `strikethrough`, e.g. `decoration underline overline` draws a line on either side of the text.

```swift
fill text {
    font "Times italic"
    text "Hello "
    text {
        font "bold"
        decoration underline
        "World"
    }
}
```

Both words are italic, but only “World” is bold and underlined. The underline is part of the geometry, so you can [extrude](builders.md#extrude) it along with the letters.

Nested `text` blocks inherit the current decorations. Use `decoration none` to remove them or specify a new set of decorations to replace them. Changing the font leaves the decorations in place.

## Wrap Width

By default, text is laid out on a single line unless you explicitly add line-breaks, either by splitting the text into multiple literals or by adding `\n` escape sequences.

But by using the `wrapwidth` option, you can force text to wrap automatically to fit a specified width. This is useful when working with programatically generated text, where it may be cumbersome to have to add logic to insert linebreaks at the right point.

```swift
text {
    wrapwidth 3
    "Hello, World!"
}
```

![Wrapped text](../../images/text-wrap.png)

Set `wrapwidth none` or `wrapwidth infinity` to disable automatic wrapping again.

**Note:** `wrapwidth` is specified in world units, not characters.

## Size and Line Height

By default, text has a line height of one world unit. The line height is not the height of the actual characters, but the distance between two consecutive lines of text. If you imagine some lined writing paper, the line height would be the distance between the lines.

To adjust the text size, you can use the [size](transforms.md#size) option:

```swift
text {
    size 2 // increase text size by 200%
    "Hello, World!"
}
```

The size in this case actually refers to the line height, so setting a size of 2 increases the line height to 2 (and increases the actual size and spacing of the characters in proportion to this height).

You can resize the text non-uniformly by passing separate width and height values for the size:

```swift
text {
    size 2 1.5 // set width to 200% and height to 150%
    "Hello, World!"
}
```

Alternatively, for extruded text, you can set the size in the shape block instead, which allows you to also set the depth at the same time:

```swift
extrude {
    size 2 2 0.5 // 200% sized text, with 50% depth
    text "Hello, World!"
}
```

## Text Measurements

Use `advance` to place one label after another. It includes the space on either side of the letters and any trailing spaces. For multiple lines, it gives the advance of the longest line. Use `bounds` to measure the visible outlines.

```swift
define greeting text "Hello "
greeting
text {
    position greeting.advance 0
    "World"
}
```

Both text and fonts have the following measurements.

- `ascent` is the distance above the baseline reserved for letters.
- `descent` is the distance below the baseline reserved for letters.
- `leading` is the extra space the font recommends between lines.
- `lineheight` is the sum of these three distances.

For example, `font.lineheight` gives the recommended baseline spacing at size 1. Measurements on a text block account for its size. They exclude extra space you add with `linespacing`.

## Line Spacing

By default, text has a line spacing of zero, meaning that consecutive lines of text with size 1 will be spaced exactly one unit apart, with no extra padding. You can increase or decrease this line spacing using the `linespacing` property. A value of 0.5 will add an additional space of 0.5 world units between consecutive lines:

```swift
text {
    linespacing 0.5
    "Hello,"
    "World!"
}
```

![+50% Line spacing](../../images/linespacing-increased.png)

A value of -0.5 will reduce the spacing by 0.5 (causing the lines to overlap by 0.5 units):

```swift
text {
    linespacing -0.5
    "Hello,"
    "World!"
}
```

![+50% Line spacing](../../images/linespacing-decreased.png)

## Letter Spacing

Use `letterspacing` inside a `text` block to add a fixed amount of space between characters. The value is measured in the text's local units, before `size` and other transforms are applied. The default is `0`, which preserves the font's normal spacing. For text of size 1, `letterspacing 0.1` adds 0.1 units between characters:

```swift
text {
    letterspacing 0.1
    "Hello, World!"
}
```

As with `linespacing`, you can change `letterspacing` between lines within the same `text` block:

```swift
text {
    letterspacing 0.1
    "Wide spacing"
    letterspacing -0.05
    "Tight spacing"
}
```

## Word Spacing

Use `wordspacing` to adjust the space between words without moving the letters within each word. For example, `wordspacing 0.2` adds 0.2 units to the width of each space. A negative value brings the words closer together.

Like `letterspacing`, `wordspacing` defaults to zero and can be set inside a nested `text` block. If you set both, their effects are added together.

## Position and Orientation

To adjust the text position and orientation, use the [position](transforms.md#position) and [orientation](transforms.md#orientation) commands:

```swift
text {
    position 2 1 // move text 2 units to the right and 1 unit up
    orientation 0.5 // rotate by 90 degrees
    "Hello World"
}
```

Or for filled or extruded text, you can set these on the containing shape block instead:

```swift
fill {
    position 1 2 3 // set the position in 3D space
    orientation 0 0.25 0 // rotate around the Y axis
    text "Hello World"
}
```

Unlike most shapes, which are positioned relative to their center, text is positioned relative to its left margin and baseline.

![Default text alignment](../../images/text-default.png)

Use `alignment` to place the text relative to its origin. The first argument is the horizontal alignment. If you supply a second argument, it sets the vertical alignment:

```swift
fill text {
    alignment center center
    "Hello"
}
```

![Centered text](../../images/text-centered.png)

Horizontal alignment accepts `left`, `center`, `right`, `leading`, and `trailing`, and applies to each line independently. Vertical alignment accepts `baseline`, `top`, `center`, and `bottom`, and applies to the whole text block. The default is `left baseline`. You can also use qualified [enum](literals.md#enums) cases such as `horizontalAlignment.center` and `verticalAlignment.center`.

Use `leading` or `trailing` to align with the start or end of the text's reading direction. For right-to-left text, `leading` aligns to the right edge and `trailing` aligns to the left. ShapeScript infers the direction for each paragraph by default (`direction natural`). Use `direction ltr` or `direction rtl` to set it explicitly.

### Vertical Text

Use `direction ttb` to read from top to bottom or `direction btt` to read from bottom to top. Both place the column below the origin. Letters stay upright, and fonts that include vertical forms can use them for punctuation.

```swift
text {
    direction ttb
    alignment center center
    "Hello"
}
```

For vertical text, `advance` measures the length of the column and `wrapwidth` limits its height. Each new column starts to the left of the preceding one.

## Language

Some fonts use different forms of the same character in different languages. Use `language` with a language tag such as `"ja"` (Japanese) or `"zh-Hant"` (Traditional Chinese) to help ShapeScript choose the appropriate glyphs.

```swift
text {
    language "ja"
    text "骨"
    text {
        language "zh-Hant"
        "骨"
    }
}
```

Nested text inherits the surrounding language. Use `language none` to clear the hint.

## Text Along a Path

Use `along` to lay out text on a path. Each line scales to fit the length of the path. The letters keep their proportions and rotate to follow the baseline:

```swift
text {
    along path {
        point 0 0
        curve 4 2
        point 8 0
    }
    "Hello, World!"
}
```

![Text along a path](../../images/text-path.png)

Use `offset` to move the lettering after it has been fitted to the path. The first component is the distance along the path, the second is the height above the baseline, and the third is the distance out of the path's plane. For example, `offset 2 0.1` moves the lettering two units along the path and lifts it 0.1 units above the baseline.

The offset leaves the scale unchanged. On an open path, ShapeScript clips glyphs whose centers move past either end. On a closed path, an offset moves the start of the fitted text around the loop.

## Fonts

To adjust the text font, you can use the `font` command. like `color` and other [material](materials.md) properties, `font` can be placed either inside the `text` block, or anywhere before it in the same scope:

```swift
font "Zapfino"
fill text "Hello World"
```

![Text with font](../../images/text-font.png)

**Note:** Some fonts are inherently much more detailed than others, and the text may take extra time to generate. You may want to set the [detail](options.md#detail) option to a lower value for text than you would for other geometry.

Font names are case-insensitive. You can use the name of an installed font or a generic family such as `serif` (Times), `sans-serif` (Helvetica), or `monospace` (Courier).

Separate font names with commas to provide fallbacks. For example, `font "Menlo, monospace"` uses Menlo if it’s available and Courier otherwise. If none of the names match, ShapeScript uses the default font and shows a warning.

The `fonts` command returns a list of available font names. This script prints them in the [console](debugging.md#logging):

```swift
for name in fonts {
    print name
}
```

You can also preview the fonts. This script displays the first ten names as 3D text, each in its own typeface:

```swift
detail 8
for name in fonts[0 to 9] {
    font name
    fill text font.name
    translate 0 -1
}
```

![Fonts](../../images/fonts.png)

### Font Styles

Use `font "Times bold italic"` to select a styled face, or use `font "bold"` or `font "italic"` to add a style to the current font. Style keywords are case-insensitive, and you can also spell `italic` as `oblique`:

```swift
font "Times italic"
text {
    text "Hello "
    text {
        font "bold"
        "World"
    }
}
```

In this example, “Hello” is italic and “World” is bold italic. If a font family lacks the requested face, ShapeScript keeps the base face and shows a warning.

Use `font "normal"` or `font "regular"` to remove both bold and italic without changing the font family. In the example above, replacing `font "bold"` with `font "normal bold"` would make “World” bold only.

Use `font "default"` to reset both the font family and style, or `font "default italic"` to select the italic face of the default font.

### Font Files

You can load a font without installing it by passing the filename or path to the `font` command:

```swift
font "filename.ttf"
```

Only fonts with a ".ttf", ".otf" or ".ttc" file extension are supported. The extension is required, or the `font` parameter will be treated as a system font rather than a file. If a relative path or filename is used, it should be specified relative to the ShapeScript file that references it.

**Note:** You can also `import` a font file to get a reusable font value without changing the current font, and then pass that value to `font` when needed (see [import](import.md#textures-and-fonts)).

Once loaded in this way, fonts will appear in the fonts list and can be referenced by name in subsequent calls. To get the name of a font that you have loaded from a file, you can print it:

```swift
font "filename.ttf"
print font.name // Prints the actual font name, e.g. "Arial"
```

The filename can be constructed dynamically by using the [string interpolation](text.md#interpolation) feature, which is sometimes useful if, for example, you have multiple font files with a common prefix or suffix:

```swift
for n in 1 to 5 {
    font "font" n ".ttf"
    text "Hello, World!"
    translate 0 -1 0
}
```

---
[Index](index.md) | Next: [Builders](builders.md)
